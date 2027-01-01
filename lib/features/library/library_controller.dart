import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../data/database.dart';
import '../../core/picker_filters.dart';
import '../../data/library_repository.dart';
import '../../data/storage_migration.dart';
import '../../core/image_format_support.dart';
import '../../import/import_service.dart';
import '../../import/parsed_book.dart';
import '../extensions/extension_models.dart';
import '../extensions/extension_store.dart';
import '../reader/reader_screen.dart';
import 'book_file_picker.dart';
import 'user_error.dart';

/// Completion filter (batch132): 未完成 includes never-opened and
/// in-progress items; there is no separate 在读/未读 split.
enum ShelfFilter { all, unfinished, finished }

extension ShelfFilterLabel on ShelfFilter {
  String get label => switch (this) {
    ShelfFilter.all => '全部',
    ShelfFilter.unfinished => '未完成',
    ShelfFilter.finished => '已完成',
  };
}

/// Content filter (batch132), by what the item itself is — local
/// file kind, or the extension item's settled container type —
/// never by which extension it came from.
enum ShelfContentFilter { all, book, comic, audio, video }

extension ShelfContentFilterLabel on ShelfContentFilter {
  String get label => switch (this) {
    ShelfContentFilter.all => '全部',
    ShelfContentFilter.book => '小说',
    ShelfContentFilter.comic => '漫画',
    ShelfContentFilter.audio => '音频',
    ShelfContentFilter.video => '视频',
  };

  /// Stored content-type key (`book`/`comic`/`audio`/`video`).
  String? get typeKey => this == ShelfContentFilter.all ? null : name;
}

/// A user-created treasure group (batch133). Since batch135 it
/// lives in the same single group row as the fixed categories
/// (全部/小说/漫画/音频/视频）, appended behind them; the whole
/// row can be reordered by dragging and each entry shown/hidden
/// with a switch in 我的分组.
class ShelfGroup {
  const ShelfGroup({required this.id, required this.name});

  final String id;
  final String name;

  Map<String, String> toJson() => {'id': id, 'name': name};
}

/// Shelf ordering (1.0.9). Persisted in app_settings so the choice
/// survives restarts; pinned books always float above the order.
enum ShelfSort { recent, title, imported, progress }

extension ShelfSortLabel on ShelfSort {
  String get label => switch (this) {
    ShelfSort.recent => '最近阅读',
    ShelfSort.title => '书名',
    ShelfSort.imported => '导入时间',
    ShelfSort.progress => '阅读进度',
  };
}

/// Shelf presentation (1.0.9), persisted in app_settings.
enum ShelfLayout { large, grid, compact, list, compactList }

extension ShelfLayoutLabel on ShelfLayout {
  String get label => switch (this) {
    ShelfLayout.large => '二列网格',
    ShelfLayout.grid => '三列网格',
    ShelfLayout.compact => '四列网格',
    ShelfLayout.list => '宽松列表',
    ShelfLayout.compactList => '紧凑列表',
  };
}

class LibraryController extends ChangeNotifier {
  LibraryController({required this.repository, required this.importService});

  final LibraryRepository repository;
  final ImportService importService;

  List<BookShelfItem> __items = const [];

  /// Every assignment invalidates the derived caches, so no refresh
  /// path (reload, import, restore, delete) can serve a stale shelf.
  List<BookShelfItem> get _items => __items;
  set _items(List<BookShelfItem> value) {
    __items = value;
    _invalidateDerived();
  }

  bool _loading = true;
  bool _importing = false;

  /// Latest per-book import progress (1.0.9 wiring): fed by the
  /// import service's onProgress on every entry point, rendered by
  /// the shell as a persistent, touch-transparent
  /// 「正在导入 i/n《name》」 capsule. Null when no import runs.
  ImportProgress? _importProgress;
  String? _loadError;
  String _query = '';
  ShelfFilter _filter = ShelfFilter.all;

  /// Unified group-row selection (batch135): `fixed:<type>` for
  /// the fixed categories, `custom:<groupId>` for user groups.
  /// One selection for the one row — fixed and custom no longer
  /// cross-filter from two rows.
  String _selectedGroupKey = 'fixed:all';

  /// Group-row arrangement: entry keys in display order plus the
  /// hidden set. Defaults to fixed categories then custom groups
  /// in creation order; 我的分组 drags/switches persist here.
  List<String> _groupRowOrder = const [];
  Set<String> _groupRowHidden = {};

  /// Settled content type per extension book id, loaded after each
  /// reload (local items resolve synchronously from their format).
  /// Unresolved aggregate items stay absent: they show under 全部
  /// only, until opening them settles the type by content.
  Map<String, String> _extensionContentTypes = const {};
  ShelfSort _sort = ShelfSort.recent;
  ShelfLayout _layout = ShelfLayout.grid;
  bool _showTitle = true;
  bool _showAuthor = true;
  Set<String> _pinnedIds = {};
  List<ShelfGroup> _groups = const [];
  Map<String, String> _bookGroupIds = const {};
  bool _prefsLoaded = false;
  String? _continueChapterTitle;
  String? _continueChapterBookId;
  Timer? _queryTimer;

  // Cached derivations, invalidated whenever items/query/filter change.
  // visibleItems/countFor are read several times per shelf build; without
  // caching every keystroke and scroll rebuild re-filtered the whole shelf.
  List<BookShelfItem>? _visibleCache;
  Map<ShelfFilter, int>? _countCache;
  Map<ShelfContentFilter, int>? _contentCountCache;

  void _invalidateDerived() {
    _visibleCache = null;
    _countCache = null;
    _contentCountCache = null;
  }

  /// Upper bound on the total size of the in-memory cover cache.
  ///
  /// Covers are decorative (a generated cover is shown instead), so past
  /// this budget the tail of the shelf simply keeps its generated cover
  /// rather than pinning every original image in RAM for the whole session.
  static const int maxCoverCacheBytes = 16 * 1024 * 1024;

  /// Covers fetched per database round-trip while filling the cache, so a
  /// large shelf never materialises every cover blob at once.
  static const int _coverLoadChunkSize = 8;

  /// Cached cover bytes by asset id, ordered least-valuable first: the
  /// tail of the shelf (least recently opened/added) is evicted first.
  final Map<int, Uint8List> _coverBytes = {};
  int _coverCacheBytes = 0;

  /// Cover ids known not to fit the budget (evicted, skipped, or larger
  /// than the whole budget). Remembering them stops every reload from
  /// re-reading their blobs only to evict something else; the set is
  /// cleared when a deletion frees cache space.
  final Set<int> _budgetSkippedCoverIds = {};

  /// Bumped by every reload/refresh so a slow earlier load cannot
  /// overwrite the items or covers of a newer one.
  int _reloadGeneration = 0;
  bool _disposed = false;

  List<BookShelfItem> get allItems => _items;
  bool get loading => _loading;
  bool get importing => _importing;

  /// Visible progress: delayed ~300ms (1.0.19) so a fast import
  /// never flashes the top capsule before the bottom completion
  /// SnackBar — the pair read as one toast jumping position.
  ImportProgress? get importProgress =>
      _importCapsuleVisible ? _importProgress : null;
  bool _importCapsuleVisible = false;

  /// Undelayed progress (tests/diagnostics); the UI reads
  /// [importProgress] so fast imports never flash the capsule.
  @visibleForTesting
  ImportProgress? get debugImportProgressRaw => _importProgress;
  Timer? _importCapsuleTimer;

  /// Import-service progress sink. The finished event of the last
  /// book is kept (capsule reads n/n) until the entry point's
  /// finally clears it, so feedback never blinks out mid-refresh.
  @visibleForTesting
  void debugOnImportProgress(ImportProgress progress) =>
      _onImportProgress(progress);

  @visibleForTesting
  void debugClearImportProgress() => _clearImportProgress();

  void _onImportProgress(ImportProgress progress) {
    _importProgress = progress;
    if (!_importCapsuleVisible && _importCapsuleTimer == null) {
      _importCapsuleTimer = Timer(const Duration(milliseconds: 300), () {
        _importCapsuleTimer = null;
        if (_importProgress != null) {
          _importCapsuleVisible = true;
          notifyListeners();
        }
      });
    }
    if (!_disposed) notifyListeners();
  }

  void _clearImportProgress() {
    _importProgress = null;
    _importCapsuleVisible = false;
    _importCapsuleTimer?.cancel();
    _importCapsuleTimer = null;
  }

  /// Bulk dispose guard: async work (reconcile, rebind, imports,
  /// cover loads) routinely completes after the controller is
  /// disposed; notifying then throws "used after being disposed".
  /// Every notify site funnels through here, so one guard covers
  /// them all instead of sprinkling `_disposed` checks per site.
  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  String? get loadError => _loadError;
  String get query => _query;
  ShelfFilter get filter => _filter;

  /// Fixed category behind the current group selection, or
  /// [ShelfContentFilter.all] when a custom group is selected.
  ShelfContentFilter get contentFilter => ShelfContentFilter.values.firstWhere(
    (e) => 'fixed:${e.name}' == _selectedGroupKey,
    orElse: () => ShelfContentFilter.all,
  );
  String get selectedGroupKey => _selectedGroupKey;
  ShelfSort get sort => _sort;
  ShelfLayout get layout => _layout;
  bool get showTitle => _showTitle;
  bool get showAuthor => _showAuthor;
  bool isPinned(String bookId) => _pinnedIds.contains(bookId);
  List<ShelfGroup> get groups => List.unmodifiable(_groups);

  /// Custom group behind the current selection, if any.
  String? get selectedGroupId => _selectedGroupKey.startsWith('custom:')
      ? _selectedGroupKey.substring('custom:'.length)
      : null;

  static String fixedGroupKey(ShelfContentFilter filter) =>
      'fixed:${filter.name}';
  static String customGroupKey(String groupId) => 'custom:$groupId';

  /// Every group-row entry key in arranged order (fixed + custom,
  /// hidden included). Sanitized against current groups, so a
  /// stale saved order can never drop or invent entries: missing
  /// fixed categories and new custom groups append at the end.
  List<String> get groupRowKeys {
    final valid = <String>{
      for (final f in ShelfContentFilter.values) fixedGroupKey(f),
      for (final g in _groups) customGroupKey(g.id),
    };
    final seen = <String>{};
    return [
      for (final key in _groupRowOrder)
        if (valid.contains(key) && seen.add(key)) key,
      for (final f in ShelfContentFilter.values)
        if (seen.add(fixedGroupKey(f))) fixedGroupKey(f),
      for (final g in _groups)
        if (seen.add(customGroupKey(g.id))) customGroupKey(g.id),
    ];
  }

  bool isGroupRowVisible(String key) => !_groupRowHidden.contains(key);

  /// Visible entry keys in arranged order; never empty (the last
  /// visible entry cannot be hidden, and a corrupt saved state
  /// falls back to showing everything).
  List<String> get visibleGroupRowKeys {
    final visible = [
      for (final key in groupRowKeys)
        if (isGroupRowVisible(key)) key,
    ];
    return visible.isEmpty ? groupRowKeys : visible;
  }

  ShelfGroup? groupForBook(String bookId) {
    final id = _bookGroupIds[bookId];
    if (id == null) return null;
    for (final group in _groups) {
      if (group.id == id) return group;
    }
    return null;
  }

  int groupCount(String groupId) =>
      _items.where((e) => _bookGroupIds[e.book.id] == groupId).length;

  /// Chapter the continue-reading card resumes in, loaded lazily
  /// after each reload (null until known / when nothing is reading).
  String? get continueChapterTitle =>
      _continueChapterBookId == continueItem?.book.id
      ? _continueChapterTitle
      : null;

  /// Cached cover bytes for [item], or null when the book has no cover,
  /// its cover has not loaded yet, or it was evicted for the cache
  /// budget. Callers render the generated cover for null.
  Uint8List? coverFor(BookShelfItem item) {
    final id = item.book.coverAssetId;
    return id == null ? null : _coverBytes[id];
  }

  @override
  void dispose() {
    _queryTimer?.cancel();
    _disposed = true;
    // Queued share-intent imports must not leave their callers
    // awaiting a future that will never complete.
    for (final entry in _queuedIncoming) {
      if (!entry.completer.isCompleted) {
        entry.completer.complete(const [
          ImportOutcome.failed(
            '导入已取消，请重新打开该文件，或在书架内导入。',
            failureKind: BookImportFailureKind.unknown,
          ),
        ]);
      }
    }
    _queuedIncoming.clear();
    _reloadGeneration++;
    _coverBytes.clear();
    _coverCacheBytes = 0;
    _budgetSkippedCoverIds.clear();
    super.dispose();
  }

  int countFor(ShelfFilter filter) {
    final cache = _countCache ??= {
      ShelfFilter.all: _items.length,
      ShelfFilter.unfinished: _items.where((e) => !e.isFinished).length,
      ShelfFilter.finished: _items.where((e) => e.isFinished).length,
    };
    return cache[filter] ?? 0;
  }

  int contentCountFor(ShelfContentFilter filter) {
    final cache = _contentCountCache ??= {
      for (final value in ShelfContentFilter.values)
        value: value == ShelfContentFilter.all
            ? _items.length
            : _items.where((e) => contentTypeOf(e) == value.typeKey).length,
    };
    return cache[filter] ?? 0;
  }

  /// The item's own content type: local items from their stored
  /// format, extension items from the type settled when shelved
  /// (or by content probing). Null = not settled yet.
  String? contentTypeOf(BookShelfItem item) {
    final format = item.book.format.toLowerCase();
    if (format == 'extension') return _extensionContentTypes[item.book.id];
    return switch (format) {
      'txt' ||
      'epub' ||
      'markdown' ||
      'md' ||
      'mobi' ||
      'azw3' ||
      'book' => 'book',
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
      _ => null,
    };
  }

  /// Fill [_extensionContentTypes] for the current shelf. Runs
  /// after the shelf paints; counts/filtering update in place.
  Future<void> _loadExtensionContentTypes(
    int generation, {
    bool notify = true,
  }) async {
    final ids = [
      for (final item in _items)
        if (item.book.format == 'extension') item.book.id,
    ];
    if (ids.isEmpty) {
      if (_extensionContentTypes.isNotEmpty && _isCurrent(generation)) {
        _extensionContentTypes = const {};
        _invalidateDerived();
        if (notify) notifyListeners();
      }
      return;
    }
    try {
      final store = ExtensionStore(repository);
      final types = await Future.wait([
        for (final id in ids) store.bookType(id),
      ]);
      if (!_isCurrent(generation)) return;
      final next = <String, String>{
        for (final (index, id) in ids.indexed)
          id: ?normalizeExtensionContentType(types[index]),
      };
      if (mapEquals(next, _extensionContentTypes)) return;
      _extensionContentTypes = next;
      _invalidateDerived();
      if (notify) notifyListeners();
    } catch (_) {
      // Type lookup is decorative filtering; 全部 keeps working.
    }
  }

  List<BookShelfItem> get visibleItems {
    final cached = _visibleCache;
    if (cached != null) return cached;
    final q = _query.trim().toLowerCase();
    final filtered = _items.where((item) {
      final matchesFilter = switch (_filter) {
        ShelfFilter.all => true,
        ShelfFilter.unfinished => !item.isFinished,
        ShelfFilter.finished => item.isFinished,
      };
      if (!matchesFilter) return false;
      final key = _selectedGroupKey;
      if (key.startsWith('custom:')) {
        if (_bookGroupIds[item.book.id] != key.substring(7)) return false;
      } else if (key != 'fixed:all' &&
          contentTypeOf(item) != key.substring(6)) {
        return false;
      }
      if (q.isEmpty) return true;
      return item.book.title.toLowerCase().contains(q) ||
          item.book.author.toLowerCase().contains(q);
    }).toList();
    filtered.sort(_compareShelfItems);
    final result = List<BookShelfItem>.unmodifiable(filtered);
    _visibleCache = result;
    return result;
  }

  /// Pinned first, then the chosen sort. Ties fall back to most
  /// recently opened / imported so the order is always stable and
  /// never reshuffles between rebuilds.
  int _compareShelfItems(BookShelfItem a, BookShelfItem b) {
    final aPinned = _pinnedIds.contains(a.book.id);
    final bPinned = _pinnedIds.contains(b.book.id);
    if (aPinned != bPinned) return aPinned ? -1 : 1;
    final primary = switch (_sort) {
      ShelfSort.recent => _compareRecent(a, b),
      ShelfSort.title => a.book.title.toLowerCase().compareTo(
        b.book.title.toLowerCase(),
      ),
      ShelfSort.imported => b.book.addedAt.compareTo(a.book.addedAt),
      ShelfSort.progress => b.fraction.compareTo(a.fraction),
    };
    if (primary != 0) return primary;
    final byAuthor = a.book.author.compareTo(b.book.author);
    if (byAuthor != 0) return byAuthor;
    return _compareRecent(a, b);
  }

  int _compareRecent(BookShelfItem a, BookShelfItem b) {
    // 最近活动 = 打开与加入取较新者：刚导入未打开的内容
    // 也排最前，不被打开过的旧内容压到最后（batch151）。
    int activity(BookShelfItem item) {
      final opened = item.book.lastOpenedAt ?? 0;
      return opened > item.book.addedAt ? opened : item.book.addedAt;
    }

    final byActivity = activity(b).compareTo(activity(a));
    if (byActivity != 0) return byActivity;
    return b.book.addedAt.compareTo(a.book.addedAt);
  }

  /// The most recently opened unfinished book, if any. Computed
  /// from lastOpenedAt directly so shelf sorting/pinning can never
  /// change which book the continue card resumes.
  BookShelfItem? get continueItem {
    BookShelfItem? best;
    for (final item in _items) {
      if (!item.isReading) continue;
      if (best == null || _compareRecent(item, best) < 0) best = item;
    }
    return best;
  }

  // -------------------------------------------------------------------
  // Shelf preferences: sort / layout / pins, persisted in app_settings
  // -------------------------------------------------------------------

  static const _sortSettingKey = 'shelf_sort_v1';
  static const _layoutSettingKey = 'shelf_layout_v1';
  static const _showTitleSettingKey = 'shelf_show_title_v1';
  static const _showAuthorSettingKey = 'shelf_show_author_v1';
  static const _pinnedSettingKey = 'shelf_pinned_ids_v1';
  static const _legacyGroupsSettingKey = 'shelf_groups_v1';
  static const _legacyBookGroupsSettingKey = 'shelf_book_groups_v1';
  static const groupsSettingKey = 'treasure_groups_v1';
  static const bookGroupsSettingKey = 'treasure_book_groups_v1';
  static const groupRowSettingKey = 'treasure_group_row_v1';

  Future<void> _loadShelfPrefs() async {
    if (_prefsLoaded) return;
    _prefsLoaded = true;
    try {
      // 五个偏好键并行读，冷启动不等串行往返。
      final values = await Future.wait([
        repository.getSetting(_sortSettingKey),
        repository.getSetting(_layoutSettingKey),
        repository.getSetting(_showTitleSettingKey),
        repository.getSetting(_showAuthorSettingKey),
        repository.getSetting(_pinnedSettingKey),
        repository.getSetting(groupsSettingKey),
        repository.getSetting(bookGroupsSettingKey),
        repository.getSetting(groupRowSettingKey),
      ]);
      _sort = ShelfSort.values.firstWhere(
        (e) => e.name == values[0],
        orElse: () => ShelfSort.recent,
      );
      _layout = ShelfLayout.values.firstWhere(
        (e) => e.name == values[1],
        orElse: () => ShelfLayout.grid,
      );
      _showTitle = values[2] != 'false';
      _showAuthor = values[3] != 'false';
      final pinnedRaw = values[4];
      if (pinnedRaw != null && pinnedRaw.isNotEmpty) {
        final decoded = jsonDecode(pinnedRaw);
        if (decoded is List) {
          _pinnedIds = {
            for (final e in decoded)
              if (e is String) e,
          };
        }
      }
      _groups = _decodeGroups(values[5]);
      _bookGroupIds = _decodeBookGroups(values[6]);
      final row = _decodeGroupRow(values[7]);
      _groupRowOrder = row.$1;
      _groupRowHidden = {...row.$2};
      _ensureSelectedVisible();
      // Old shelf-group records stay purged; batch133 groups use
      // new keys so a legacy backup cannot resurrect stale data.
      unawaited(
        repository.deleteSetting(_legacyGroupsSettingKey).catchError((_) {}),
      );
      unawaited(
        repository
            .deleteSetting(_legacyBookGroupsSettingKey)
            .catchError((_) {}),
      );
      _invalidateDerived();
    } catch (_) {
      // Corrupt/absent prefs degrade to defaults; never block shelf.
    }
  }

  void _persistSetting(String key, String value) {
    unawaited(repository.setSetting(key, value).catchError((_) {}));
  }

  void setSort(ShelfSort value) {
    if (_sort == value) return;
    _sort = value;
    _invalidateDerived();
    notifyListeners();
    _persistSetting(_sortSettingKey, value.name);
  }

  void setLayout(ShelfLayout value) {
    if (_layout == value) return;
    _layout = value;
    notifyListeners();
    _persistSetting(_layoutSettingKey, value.name);
  }

  void setShowTitle(bool value) {
    if (_showTitle == value) return;
    _showTitle = value;
    notifyListeners();
    _persistSetting(_showTitleSettingKey, '$value');
  }

  void setShowAuthor(bool value) {
    if (_showAuthor == value) return;
    _showAuthor = value;
    notifyListeners();
    _persistSetting(_showAuthorSettingKey, '$value');
  }

  void togglePin(String bookId) {
    if (!_pinnedIds.remove(bookId)) _pinnedIds.add(bookId);
    _invalidateDerived();
    notifyListeners();
    _persistSetting(_pinnedSettingKey, jsonEncode(_pinnedIds.toList()));
  }

  static List<ShelfGroup> _decodeGroups(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final seen = <String>{};
      return [
        for (final entry in decoded)
          if (entry is Map &&
              entry['id'] is String &&
              entry['name'] is String &&
              (entry['id'] as String).isNotEmpty &&
              (entry['name'] as String).trim().isNotEmpty &&
              seen.add(entry['id'] as String))
            ShelfGroup(
              id: entry['id'] as String,
              name: (entry['name'] as String).trim(),
            ),
      ];
    } catch (_) {
      return const [];
    }
  }

  static Map<String, String> _decodeBookGroups(String? raw) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      return {
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is String)
            entry.key as String: entry.value as String,
      };
    } catch (_) {
      return const {};
    }
  }

  void _persistGroups() {
    _persistSetting(
      groupsSettingKey,
      jsonEncode([for (final group in _groups) group.toJson()]),
    );
  }

  void _persistBookGroups() {
    _persistSetting(bookGroupsSettingKey, jsonEncode(_bookGroupIds));
  }

  static (List<String>, Set<String>) _decodeGroupRow(String? raw) {
    if (raw == null || raw.isEmpty) return (const [], const {});
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return (const [], const {});
      List<String> strings(Object? value) => value is List
          ? [
              for (final e in value)
                if (e is String) e,
            ]
          : const [];
      return (strings(decoded['order']), strings(decoded['hidden']).toSet());
    } catch (_) {
      return (const [], const {});
    }
  }

  void _persistGroupRow() {
    _persistSetting(
      groupRowSettingKey,
      jsonEncode({
        'order': groupRowKeys,
        'hidden': [
          for (final key in groupRowKeys)
            if (_groupRowHidden.contains(key)) key,
        ],
      }),
    );
  }

  /// Selection must stay on a visible entry: hiding the selected
  /// group falls back to the first visible one.
  void _ensureSelectedVisible() {
    final visible = visibleGroupRowKeys;
    if (!visible.contains(_selectedGroupKey)) {
      _selectedGroupKey = visible.first;
      _invalidateDerived();
    }
  }

  void setSelectedGroupKey(String key) {
    if (_selectedGroupKey == key || !groupRowKeys.contains(key)) return;
    // Selecting a hidden entry (from the groups page) shows it.
    if (_groupRowHidden.remove(key)) _persistGroupRow();
    _selectedGroupKey = key;
    _invalidateDerived();
    notifyListeners();
  }

  /// Show/hide one group-row entry. The last visible entry
  /// cannot be hidden, so the row never disappears entirely.
  void setGroupRowVisible(String key, bool visible) {
    if (!groupRowKeys.contains(key)) return;
    if (visible) {
      if (!_groupRowHidden.remove(key)) return;
    } else {
      if (_groupRowHidden.contains(key)) return;
      if (visibleGroupRowKeys.length <= 1) return;
      _groupRowHidden = {..._groupRowHidden, key};
    }
    _ensureSelectedVisible();
    notifyListeners();
    _persistGroupRow();
  }

  /// Drag-reorder the whole group row (fixed + custom together,
  /// onReorderItem semantics). Custom-group order follows the
  /// row so 我的管理/移动分组 lists stay in the same order.
  void reorderGroupRow(int oldIndex, int newIndex) {
    final keys = groupRowKeys;
    if (oldIndex < 0 || oldIndex >= keys.length) return;
    final next = [...keys];
    final moved = next.removeAt(oldIndex);
    next.insert(newIndex.clamp(0, next.length), moved);
    _groupRowOrder = next;
    final byId = {for (final g in _groups) g.id: g};
    _groups = [
      for (final key in next)
        if (key.startsWith('custom:')) byId[key.substring(7)]!,
    ];
    notifyListeners();
    _persistGroupRow();
    _persistGroups();
  }

  /// Creates a group and returns it, or null for a blank/duplicate
  /// name. New groups append to the end; drag to reorder.
  ShelfGroup? createGroup(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty ||
        _groups.any((e) => e.name.toLowerCase() == trimmed.toLowerCase())) {
      return null;
    }
    final group = ShelfGroup(
      id: 'g${DateTime.now().microsecondsSinceEpoch}',
      name: trimmed,
    );
    _groups = [..._groups, group];
    // New groups append behind everything already in the row.
    _groupRowOrder = [...groupRowKeys];
    notifyListeners();
    _persistGroups();
    _persistGroupRow();
    return group;
  }

  /// Deletes a user-created group (batch136). Books in it are
  /// NOT deleted — they just leave the group. Fixed categories
  /// are not groups and cannot be deleted (unknown id → false).
  /// Row order/hidden and the current selection are cleaned up:
  /// deleting the selected group falls back to the first visible
  /// entry, and deleting the last visible entry unhides the
  /// first remaining one so the row never disappears.
  bool deleteGroup(String groupId) {
    if (!_groups.any((e) => e.id == groupId)) return false;
    final key = customGroupKey(groupId);
    _groups = [
      for (final g in _groups)
        if (g.id != groupId) g,
    ];
    _bookGroupIds = {
      for (final entry in _bookGroupIds.entries)
        if (entry.value != groupId) entry.key: entry.value,
    };
    _groupRowOrder = [
      for (final k in groupRowKeys)
        if (k != key) k,
    ];
    _groupRowHidden = {..._groupRowHidden}..remove(key);
    if (visibleGroupRowKeys.every(_groupRowHidden.contains)) {
      _groupRowHidden.remove(groupRowKeys.first);
    }
    _ensureSelectedVisible();
    _invalidateDerived();
    notifyListeners();
    _persistGroups();
    _persistBookGroups();
    _persistGroupRow();
    return true;
  }

  /// Reorders custom groups among themselves (legacy entry; the
  /// groups page drags the unified row via [reorderGroupRow]).
  void reorderGroup(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= _groups.length) return;
    final next = [..._groups];
    final group = next.removeAt(oldIndex);
    next.insert(newIndex.clamp(0, next.length), group);
    _groups = next;
    // Keep custom entries in the row in the same relative order.
    final customKeys = [for (final g in next) customGroupKey(g.id)];
    var slot = 0;
    _groupRowOrder = [
      for (final key in groupRowKeys)
        key.startsWith('custom:') ? customKeys[slot++] : key,
    ];
    notifyListeners();
    _persistGroups();
    _persistGroupRow();
  }

  void setSelectedGroup(String? groupId) => setSelectedGroupKey(
    groupId == null ? 'fixed:all' : customGroupKey(groupId),
  );

  /// Moves books into [groupId], or out of any group when null.
  void moveBooksToGroup(Iterable<String> bookIds, String? groupId) {
    if (groupId != null && !_groups.any((e) => e.id == groupId)) return;
    final next = {..._bookGroupIds};
    for (final id in bookIds) {
      if (groupId == null) {
        next.remove(id);
      } else {
        next[id] = groupId;
      }
    }
    if (mapEquals(next, _bookGroupIds)) return;
    _bookGroupIds = next;
    _invalidateDerived();
    notifyListeners();
    _persistBookGroups();
  }

  /// Loads the continue card's chapter title in the background;
  /// the card renders without it until this lands.
  Future<void> _loadContinueChapter({
    bool notify = true,
    int? generation,
  }) async {
    final item = continueItem;
    if (item == null) {
      _continueChapterTitle = null;
      _continueChapterBookId = null;
      return;
    }
    try {
      final stats = await repository.bookDetailStats(item.book.id);
      if (_disposed) return;
      if (generation != null && !_isCurrent(generation)) return;
      // Only publish if the continue book is still the same one.
      if (continueItem?.book.id != item.book.id) return;
      final changed =
          _continueChapterBookId != item.book.id ||
          _continueChapterTitle != stats.currentChapterTitle;
      _continueChapterBookId = item.book.id;
      _continueChapterTitle = stats.currentChapterTitle;
      if (notify && changed) notifyListeners();
    } catch (_) {
      // Decorative line; the card works without it.
    }
  }

  bool _reconciled = false;

  bool _preloaded = false;

  /// 冷启动预热（main 在 runApp 前调用）：偏好+书架列表+进度+
  /// 头部封面一次备齐，首帧直接出列表，不出现加载页。
  /// 封面只预热头部 24 本，其余进书架后后台补齐。
  Future<void> preload() async {
    await reload(coverLimit: 24);
    await _loadContinueChapter();
    _preloaded = true;
    // 剩余封面后台继续补，不挡首帧。
    unawaited(_loadMissingCovers(_reloadGeneration));
  }

  Future<void> init() async {
    if (!_preloaded) await reload(showSpinner: true);
    // 宝藏空闲预热最近一本已缓存章节（batch143）：退出软件
    // 重进后点开直接命中会话缓存；只读落盘缓存，绝不为
    // 预热发网络/扩展请求。
    unawaited(
      Future<void>.delayed(
        const Duration(milliseconds: 600),
        prewarmRecentCached,
      ),
    );
    // Bad-book reconciliation (#3) runs after the first shelf paint
    // and never blocks it: broken marks / orphan cleanup land in the
    // background, then the shelf refreshes quietly if anything
    // changed. The 1h orphan grace in the service protects any
    // import that starts meanwhile.
    if (!_reconciled) {
      _reconciled = true;
      unawaited(_reconcileInBackground());
    }
  }

  @visibleForTesting
  Future<void> prewarmRecentCached() async {
    try {
      if (_disposed || _items.isEmpty) return;
      final item = _items.first;
      final book = item.book;
      final metas = await repository.getChapterMetas(book.id);
      if (metas.isEmpty) return;
      var idx = item.progress?.chapterIndex ?? 0;
      while (idx < metas.length && metas[idx].kind == 'volume') {
        idx++;
      }
      if (idx >= metas.length) idx = metas.length - 1;
      if (idx < 0) idx = 0;
      final type = book.format == 'extension'
          ? await ExtensionStore(repository).bookType(book.id)
          : (book.format == 'audio' ||
                book.format == 'video' ||
                book.format == 'comic')
          ? book.format
          : 'book';
      final locator = metas[idx].locator;
      if ((type == 'audio' || type == 'video') && locator != null) {
        await ExtensionStore(repository)
            .prewarmCachedChapter(book.id, locator, type);
        return;
      }
      if (type == 'book') {
        final row = await repository.getChapter(book.id, idx);
        // 扩展小说只有正文已落盘才预热解码；未缓存不现取。
        if (row != null &&
            (book.format != 'extension' || row.blocksJson.isNotEmpty)) {
          await repository.loadChapterContent(book, row);
        }
      }
      // 漫画：目录已进会话缓存，图片列表/字节落盘命中；
      // 会话内返回重进另有静态字节缓存。
    } catch (_) {
      // 预热失败不影响宝藏与正常打开。
    }
  }

  Future<Directory> _booksDirectory() async {
    final documents = await getApplicationDocumentsDirectory();
    return Directory('${documents.path}${Platform.pathSeparator}moli_books');
  }

  Future<void> _reconcileInBackground() async {
    try {
      final booksDir = await _booksDirectory();
      // 1.0.5 data-safety pass first: broken rows (missing original /
      // zero chapters) have their progress/bookmarks/highlights moved
      // to pending records and are removed, so re-importing the same
      // book restores everything instead of reporting "duplicate".
      final dataReport = await repository.reconcileBrokenBooks(
        sourceDirectory: booksDir,
      );
      final report = await importService.reconcileLibrary(
        booksDirectory: booksDir,
      );
      // 1.0.6 storage migration: compress legacy plain chapter rows
      // and delete orphan original copies, freeing app data. Kept
      // EPUB copies are counted, never deleted behind the user.
      final migration = StorageMigration(repository);
      final compressed = await migration.compressExistingChapters();
      await migration.cleanupLegacyCopies(booksDirectory: booksDir);
      notifyListeners();
      if (compressed.chaptersCompressed > 0) {
        if (!_disposed) await reload();
      }
      if (_disposed) return;
      if (!dataReport.isClean ||
          report.brokenBookIds.isNotEmpty ||
          report.orphansRemoved > 0) {
        await reload();
      }
    } catch (_) {
      // Reconciliation is self-healing best-effort; a failure here
      // must never take the shelf down with it.
    }
  }

  /// [coalesce] (batch185, container -> treasure return): when the
  /// shelf already has items, hold the single notify until items,
  /// continue-chapter, content types and missing covers are all
  /// in, so the return paints once instead of flashing through
  /// 3-4 successive rebuilds (list, then card title, then covers).
  Future<void> reload({
    bool showSpinner = false,
    int? coverLimit,
    bool coalesce = false,
  }) async {
    await _loadShelfPrefs();
    final generation = ++_reloadGeneration;
    if (showSpinner) {
      _loading = true;
      _loadError = null;
      notifyListeners();
    }
    try {
      final items = await repository.listShelf();
      if (!_isCurrent(generation)) return;
      final hadItems = __items.isNotEmpty;
      _items = items;
      _invalidateDerived();
      _pruneCoversToShelf();
      _loadError = null;
      _loading = false;
      if (coalesce && hadItems) {
        await Future.wait([
          _loadContinueChapter(notify: false, generation: generation),
          _loadExtensionContentTypes(generation, notify: false),
          _loadMissingCovers(generation, limit: coverLimit, notify: false),
        ]);
        if (!_isCurrent(generation)) return;
        notifyListeners();
        return;
      }
      // Shelf first: books appear immediately (with generated covers
      // where artwork is still missing) and covers fill in afterwards.
      notifyListeners();
    } catch (error) {
      if (!_isCurrent(generation)) return;
      // Never surface raw exceptions (SqliteException etc.) to the
      // shelf; the error view offers a retry instead. The downgrade
      // message is authored for users and shown verbatim.
      _loadError = error is DatabaseDowngradeException
          ? error.message
          : '书架数据读取失败。你的书籍文件仍保存在本机，'
                '可点「再试一次」重新读取；若反复出现，请重启应用后再试。';
      _loading = false;
      notifyListeners();
      return;
    }
    unawaited(_loadContinueChapter(generation: generation));
    unawaited(_loadExtensionContentTypes(generation));
    await _loadMissingCovers(generation, limit: coverLimit);
  }

  bool _isCurrent(int generation) =>
      generation == _reloadGeneration && !_disposed;

  /// Debounced: typing re-filters and rebuilds the whole shelf, so only
  /// apply once the user pauses (clearing applies immediately).
  void setQuery(String value) {
    _queryTimer?.cancel();
    if (value.isEmpty) {
      if (_query == value) return;
      _query = value;
      _invalidateDerived();
      notifyListeners();
      return;
    }
    _queryTimer = Timer(const Duration(milliseconds: 160), () {
      if (_disposed || _query == value) return;
      _query = value;
      _invalidateDerived();
      notifyListeners();
    });
  }

  void setFilter(ShelfFilter value) {
    if (_filter == value) return;
    _filter = value;
    _invalidateDerived();
    notifyListeners();
  }

  void setContentFilter(ShelfContentFilter value) =>
      setSelectedGroupKey(fixedGroupKey(value));

  /// Imports one picked/shared document. The native side hands over
  /// pending in-app candidates or a saved third-party document. The
  /// import never opens a second consent dialog and never keeps an
  /// app-private fallback copy: an EPUB takes the persistable grant and
  /// references the user's file only when the location supports it.
  ///
  /// Legacy entries still work unchanged: a local path imports from that
  /// path, an already-`isReferenced` URI imports by reference. Returns
  /// null when the user cancelled, so the caller simply drops it from
  /// the outcomes (a cancel is not a failure).
  ///
  /// One bad book must not lose the rest of the batch: unexpected
  /// errors become that book's failed outcome, not the whole pick's.
  Future<ImportOutcome?> _importPicked(
    PickedBookFile file,
    Directory booksDir, {
    int progressIndex = 1,
    int progressTotal = 1,
  }) async {
    try {
      if (file.isPending) {
        return await _importPending(
          file,
          booksDir,
          progressIndex: progressIndex,
          progressTotal: progressTotal,
        );
      }
      if (file.isReferenced) {
        return await importService.importReferencedBook(
          uri: file.uri,
          displayName: file.name,
          booksDirectory: booksDir,
          progressIndex: progressIndex,
          progressTotal: progressTotal,
          onProgress: _onImportProgress,
        );
      }
      return await importService.importNativeFile(
        file: File(file.path),
        displayName: file.name,
        booksDirectory: booksDir,
        progressIndex: progressIndex,
        progressTotal: progressTotal,
        onProgress: _onImportProgress,
      );
    } catch (_) {
      return const ImportOutcome.failed(
        '这本书导入时应用内处理出错，请重试；若反复出现，请把文件保存到本地存储后再导入',
        failureKind: BookImportFailureKind.unknown,
      );
    }
  }

  /// Imports a pending candidate without asking the reader to choose an
  /// import mode again. Only EPUB can be read in place over a persisted
  /// URI; TXT/Markdown/MOBI/AZW3 are parsed into the shelf once and
  /// never leave a copy behind, so they need no long-lived grant.
  Future<ImportOutcome?> _importPending(
    PickedBookFile file,
    Directory booksDir, {
    int progressIndex = 1,
    int progressTotal = 1,
  }) async {
    if (!file.referenceable) {
      // TXT/Markdown/MOBI/AZW3 are read through the temporary document
      // grant into the library and do not keep the source file.
      return importService.importReferencedBook(
        uri: file.uri,
        displayName: file.name,
        booksDirectory: booksDir,
        progressIndex: progressIndex,
        progressTotal: progressTotal,
        onProgress: _onImportProgress,
      );
    }
    // Already granted: reference directly without taking the grant
    // again. If the user's chosen location cannot be authorized for
    // long-term reading, stop here and ask them to choose a local file;
    // never retain an app-private fallback copy.
    final granted =
        file.persistable || await NativeBookPicker.takePersistable(file.uri);
    if (granted) {
      return importService.importReferencedBook(
        uri: file.uri,
        displayName: file.name,
        booksDirectory: booksDir,
        progressIndex: progressIndex,
        progressTotal: progressTotal,
        onProgress: _onImportProgress,
      );
    }
    return ImportOutcome.failed(
      '这个位置无法长期授权，不能直接引用原文件。请把书籍保存到手机本地存储文件夹后重新导入。',
      failureKind: BookImportFailureKind.unreadable,
    );
  }

  /// Native picker failures carry user-authored Chinese messages
  /// (too many files, oversize, empty, copy failed…); pass those
  /// through instead of collapsing every failure into one generic
  /// line. Technical-looking text still falls back.
  static ImportOutcome _pickerFailure(Object error, String fallback) {
    if (error is PlatformException) {
      final message = sanitizeUserMessage(error.message, '');
      if (message.isNotEmpty) {
        return ImportOutcome.failed(
          message,
          failureKind: switch (error.code) {
            'too_many' => BookImportFailureKind.tooLarge,
            'copy_failed' => BookImportFailureKind.unreadable,
            _ => BookImportFailureKind.unknown,
          },
        );
      }
    }
    return ImportOutcome.failed(
      fallback,
      failureKind: BookImportFailureKind.unreadable,
    );
  }

  /// Re-select recovery (broken referenced book / legacy copy):
  /// pick the file again, verify by digest, repoint the row.
  /// Returns null on success, else a user-facing message.
  Future<String?> rebindBookSource(String bookId) async {
    final PickedBookBatch batch;
    try {
      batch = await NativeBookPicker.pickBooks();
    } catch (error) {
      // Unsupported platform / missing plugin must not bubble raw
      // technical text into Settings (mirrors pickAndImport).
      return userFacingErrorMessage(error, '无法打开文件选择器，请重试。');
    }
    if (batch.files.isEmpty) {
      // A rejected pick explains itself; only a true cancel is silent.
      return batch.failures.isEmpty
          ? '已取消选择'
          : sanitizeUserMessage(
              batch.failures.first.message,
              '所选文件无法使用，请重新选择。',
            );
    }
    final file = batch.files.first;
    if (file.isPending) {
      // The picker hands over a candidate; no second import-mode prompt.
      if (!file.referenceable) {
        return '只有 EPUB、音频、视频支持直接引用原文件；其他格式导入时不保留副本，无需重新关联';
      }
      if (!file.persistable) {
        final granted = await NativeBookPicker.takePersistable(file.uri);
        if (!granted) {
          return '这个位置不支持长期授权，无法引用原文件；请把文件保存到手机本地存储后再选择';
        }
      }
    } else if (!file.isReferenced) {
      return '所选位置不支持长期引用，请把文件保存到本地存储后再选择';
    }
    final ImportOutcome outcome;
    try {
      outcome = await importService.rebindBookSource(
        bookId: bookId,
        uri: file.uri,
        displayName: file.name,
        // Lets recovery heal from an app-storage copy when the
        // re-selected document cannot be read in place (1.0.7).
        booksDirectory: await _booksDirectory(),
        onProgress: _onImportProgress,
      );
    } finally {
      _clearImportProgress();
      if (!_disposed) notifyListeners();
    }
    if (!outcome.isSuccess) {
      return sanitizeUserMessage(outcome.message, '恢复失败，请重试。');
    }
    notifyListeners();
    await reload();
    return null;
  }

  Future<List<ImportOutcome>> pickAndImport() async {
    if (_importing) return const [];
    _importing = true;
    notifyListeners();
    try {
      if (!kIsWeb) {
        // Android: stream the document from SAF to an incoming file without
        // sending hundreds of MB over the platform channel.
        final batch = await NativeBookPicker.pickBooks();
        // Cancelled pick: no files and no failures. A batch whose
        // files were all rejected still returns one failed outcome
        // per file instead of looking like a cancel (1.0.9).
        if (batch.files.isEmpty && batch.failures.isEmpty) {
          return const [];
        }
        final outcomes = <ImportOutcome>[];
        if (batch.files.isNotEmpty) {
          final booksDir = await _booksDirectory();
          for (var i = 0; i < batch.files.length; i++) {
            final outcome = await _importPicked(
              batch.files[i],
              booksDir,
              progressIndex: i + 1,
              progressTotal: batch.files.length,
            );
            if (outcome != null) outcomes.add(outcome);
          }
          await _refreshAfterImport();
        }
        // Per-file native failures join the outcomes so the batch
        // summary counts and names them (native appends them after
        // the importable entries, order within each list kept).
        outcomes.addAll(batch.failures.map((f) => f.toOutcome()));
        return outcomes;
      }
      final files = await openFiles(
        acceptedTypeGroups: const [bookPickerGroup],
      );
      if (files.isEmpty) return const [];
      final inputs = <ImportFileData>[];
      for (final file in files) {
        inputs.add(
          ImportFileData(name: file.name, bytes: await file.readAsBytes()),
        );
      }
      return await _finishImport(inputs);
    } catch (error) {
      return [_pickerFailure(error, '无法读取所选文件，请确认文件可访问后重试。')];
    } finally {
      _importing = false;
      _clearImportProgress();
      notifyListeners();
      // Share-intent files that arrived during this import were
      // queued; run them now instead of stranding them (1.0.11).
      _kickQueuedDrain();
    }
  }

  /// Reads the bundled original sample book. Useful on first launch and for
  /// previewing the reader without hunting for an EPUB.
  Future<List<ImportOutcome>> importSample() async {
    if (_importing) return const [];
    _importing = true;
    notifyListeners();
    try {
      final text = await rootBundle.loadString('assets/samples/茉莉与旧书页.txt');
      final bytes = Uint8List.fromList(utf8.encode(text));
      return await _finishImport([
        ImportFileData(name: '茉莉与旧书页.txt', bytes: bytes),
      ]);
    } catch (_) {
      return const [ImportOutcome.failed('示例导入失败，请稍后重试。')];
    } finally {
      _importing = false;
      _clearImportProgress();
      notifyListeners();
      // Share-intent files that arrived during this import were
      // queued; run them now instead of stranding them (1.0.11).
      _kickQueuedDrain();
    }
  }

  Future<List<ImportOutcome>> _finishImport(List<ImportFileData> files) async {
    // Pass the books directory so a large EPUB arriving as bytes is
    // written to disk and read lazily per chapter instead of being
    // unpacked whole into memory (1.0.5 memory decoupling). On web /
    // in tests without path_provider this degrades to the eager path
    // under its byte budget.
    Directory? booksDir;
    if (!kIsWeb) {
      try {
        booksDir = await _booksDirectory();
      } catch (_) {
        booksDir = null;
      }
    }
    final outcomes = await importService.importFiles(
      files,
      booksDirectory: booksDir,
      onProgress: _onImportProgress,
    );
    await _refreshAfterImport();
    return outcomes;
  }

  Future<void> _refreshAfterImport() async {
    // A restored backup may hold records for a book that was not on
    // the device yet; importing that book applies them automatically.
    await repository.applyPendingBackupRecords().catchError((_) => 0);
    final generation = ++_reloadGeneration;
    final items = await repository.listShelf();
    if (!_isCurrent(generation)) return;
    _items = items;
    // 1.0.4 bug: this refresh (every import entry point funnels here)
    // replaced _items without invalidating the derived caches, so
    // visibleItems/countFor kept serving the pre-import shelf until
    // the user switched filter (which invalidates) and came back.
    _invalidateDerived();
    _pruneCoversToShelf();
    _loading = false;
    _loadError = null;
    notifyListeners();
    unawaited(_loadContinueChapter(generation: generation));
    await _loadMissingCovers(generation);
  }

  /// Share-intent batches waiting for the current import to finish.
  /// Each entry carries its own completer so the caller that handed
  /// the files over still receives *its* outcomes (announce/open)
  /// whenever the batch actually runs.
  final List<_QueuedImport> _queuedIncoming = [];

  /// Imports files handed over by other apps (VIEW/SEND intents),
  /// reusing the same dedupe/locking/limits as the in-app picker.
  /// Files arriving mid-import are queued, never dropped; their
  /// per-file [failures] queue alongside and join the outcomes.
  ///
  /// Queue-loss windows closed here (1.0.11): the old loop drained
  /// the queue only between batches, so files arriving during the
  /// post-import shelf refresh — or at any point during a picker /
  /// sample / data import, which never drained the queue at all —
  /// were stranded until some later share happened to arrive. Now
  /// every import entry point kicks the drain when it finishes, and
  /// the drain re-checks the queue after refreshing.
  Future<List<ImportOutcome>> importNativeFiles(
    List<PickedBookFile> files, {
    List<PickBatchFailure> failures = const [],
  }) {
    if (files.isEmpty) {
      return Future.value([for (final f in failures) f.toOutcome()]);
    }
    final entry = _QueuedImport(files, failures);
    _queuedIncoming.add(entry);
    _kickQueuedDrain();
    return entry.completer.future;
  }

  /// Starts draining [_queuedIncoming] unless an import is already
  /// running (that import's exit path kicks again).
  void _kickQueuedDrain() {
    if (_importing || _queuedIncoming.isEmpty || _disposed) return;
    _importing = true;
    notifyListeners();
    unawaited(_drainQueuedIncoming());
  }

  Future<void> _drainQueuedIncoming() async {
    try {
      final booksDir = await _booksDirectory();
      while (_queuedIncoming.isNotEmpty) {
        final done = <(_QueuedImport, List<ImportOutcome>)>[];
        while (_queuedIncoming.isNotEmpty) {
          final entry = _queuedIncoming.removeAt(0);
          final outcomes = <ImportOutcome>[];
          for (var i = 0; i < entry.files.length; i++) {
            final outcome = await _importPicked(
              entry.files[i],
              booksDir,
              progressIndex: i + 1,
              progressTotal: entry.files.length,
            );
            if (outcome != null) outcomes.add(outcome);
          }
          outcomes.addAll(entry.failures.map((f) => f.toOutcome()));
          done.add((entry, outcomes));
        }
        // Refresh before completing: callers open/announce the
        // imported book from the shelf snapshot, so it must already
        // contain the new rows. Arrivals during the refresh are
        // picked up by the outer loop instead of being stranded.
        await _refreshAfterImport();
        for (final (entry, outcomes) in done) {
          if (!entry.completer.isCompleted) {
            entry.completer.complete(outcomes);
          }
        }
      }
    } catch (error) {
      // _importPicked isolates per-file errors; reaching here means
      // the batch could not even start (e.g. no books directory).
      // Fail every queued caller instead of stranding its future.
      final failure = _pickerFailure(error, '无法读取分享的文件，请重新打开该文件，或在书架内导入。');
      final stranded = List<_QueuedImport>.of(_queuedIncoming);
      _queuedIncoming.clear();
      for (final entry in stranded) {
        if (!entry.completer.isCompleted) {
          entry.completer.complete([failure]);
        }
      }
    } finally {
      _importing = false;
      _clearImportProgress();
      notifyListeners();
      _kickQueuedDrain();
    }
  }

  /// Test seam (1.0.15 blocker fix): production imports arrive
  /// through the picker/share queue; tests drive the same
  /// _finishImport path through here.
  @visibleForTesting
  Future<List<ImportOutcome>> importData(List<ImportFileData> files) async {
    if (_importing) return const [];
    _importing = true;
    notifyListeners();
    try {
      return await _finishImport(files);
    } finally {
      _importing = false;
      _clearImportProgress();
      notifyListeners();
      // Share-intent files that arrived during this import were
      // queued; run them now instead of stranding them (1.0.11).
      _kickQueuedDrain();
    }
  }

  /// 书已从数据库删除后清书架侧残留（阅读器缓存/置顶）。
  /// 扩展页移除与书架删除共用，避免再进时旧置顶复活。
  void forgetRemovedBook(String bookId) {
    ReaderScreen.clearBookCaches(bookId);
    if (_pinnedIds.remove(bookId)) {
      _persistSetting(_pinnedSettingKey, jsonEncode(_pinnedIds.toList()));
    }
    if (_bookGroupIds.containsKey(bookId)) {
      _bookGroupIds = {..._bookGroupIds}..remove(bookId);
      _persistBookGroups();
    }
  }

  Future<void> deleteBook(String bookId) async {
    unawaited(ExtensionStore(repository).clearComicImageCache(bookId));
    // Capture the cover id before deletion. reload() prunes it too, but
    // removing it here frees the bytes even if that reload then fails.
    final coverAssetId = _items
        .where((item) => item.book.id == bookId)
        .map((item) => item.book.coverAssetId)
        .firstOrNull;
    // Delete through the import service's per-digest lock (#4): a
    // re-import of the same file can never interleave and lose its
    // original, and a stale delete of an already-replaced copy is a
    // no-op via expectedAddedAt.
    final expectedAddedAt = _items
        .where((item) => item.book.id == bookId)
        .map((item) => item.book.addedAt)
        .firstOrNull;
    await importService.deleteBookSafely(
      bookId,
      expectedAddedAt: expectedAddedAt,
    );
    // deleteBookSafely re-writes the broken marker; removing a book leaves
    // no trace of it behind.
    try {
      await repository.deleteSetting('book_broken:$bookId');
    } catch (_) {
      // Marker cleanup is best-effort; the shelf row is already gone.
    }
    forgetRemovedBook(bookId);
    if (coverAssetId != null &&
        !_items.any(
          (item) =>
              item.book.id != bookId && item.book.coverAssetId == coverAssetId,
        )) {
      _removeCover(coverAssetId);
      _budgetSkippedCoverIds.remove(coverAssetId);
    }
    // A deletion may have freed cache space: let budget-skipped covers
    // be retried by the reload below.
    _budgetSkippedCoverIds.clear();
    await reload();
  }

  /// 批量删除（我的管理多选）：逐本走同一安全删除路径，最后只
  /// reload 一次。扩展书整本删缓存与记录，本地书删整本。
  Future<void> deleteBooks(List<String> bookIds) async {
    final store = ExtensionStore(repository);
    for (final id in bookIds) {
      unawaited(store.clearComicImageCache(id));
    }
    for (final bookId in bookIds) {
      final coverAssetId = _items
          .where((item) => item.book.id == bookId)
          .map((item) => item.book.coverAssetId)
          .firstOrNull;
      final expectedAddedAt = _items
          .where((item) => item.book.id == bookId)
          .map((item) => item.book.addedAt)
          .firstOrNull;
      await importService.deleteBookSafely(
        bookId,
        expectedAddedAt: expectedAddedAt,
      );
      try {
        await repository.deleteSetting('book_broken:$bookId');
      } catch (_) {}
      forgetRemovedBook(bookId);
      if (coverAssetId != null &&
          !_items.any(
            (item) =>
                item.book.id != bookId &&
                item.book.coverAssetId == coverAssetId,
          )) {
        _removeCover(coverAssetId);
      }
    }
    _budgetSkippedCoverIds.clear();
    await reload();
  }

  /// 清理缓存（我的管理多选）：扩展书清正文缓存，保留书架与
  /// 进度；本地书无正文缓存。返回清掉的章节数。
  Future<int> clearBookCache(List<String> bookIds) async {
    final cleared = await repository.clearExtensionChapterCache(bookIds);
    final store = ExtensionStore(repository);
    for (final id in bookIds) {
      ReaderScreen.clearBookCaches(id);
      unawaited(store.clearComicImageCache(id));
    }
    notifyListeners();
    return cleared;
  }

  // -------------------------------------------------------------------
  // Book metadata editing (1.0.9 detail page)
  // -------------------------------------------------------------------

  Future<void> updateBookMetadata(
    String bookId, {
    required String title,
    required String author,
  }) async {
    await repository.updateBookMetadata(bookId, title: title, author: author);
    await reload();
  }

  /// Largest user-picked cover accepted; bigger images are refused
  /// with a clear message instead of bloating the database.
  static const int maxCoverPickBytes = 12 * 1024 * 1024;

  /// Picks a cover image through the existing file_selector
  /// dependency (no new plugin). Returns null when cancelled;
  /// throws [CoverPickException] with a user-facing message for
  /// oversize/unreadable picks.
  Future<({Uint8List bytes, String mimeType})?> pickCoverImage() async {
    final file = await openFile(acceptedTypeGroups: [imagePickerGroup('封面图片')]);
    if (file == null) return null;
    final length = await file.length();
    if (length > maxCoverPickBytes) {
      throw const CoverPickException('这张图片太大了，请选择 12MB 以内的图片作为封面。');
    }
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) {
      throw const CoverPickException('这张图片无法读取，请换一张试试。');
    }
    if (bytes.length > maxCoverPickBytes) {
      throw const CoverPickException('这张图片太大了，请选择 12MB 以内的图片作为封面。');
    }
    final modern = sniffModernImageFormat(bytes);
    if (modern != null) return (bytes: bytes, mimeType: modern.mimeType);
    final name = file.name.toLowerCase();
    final mimeType = name.endsWith('.png')
        ? 'image/png'
        : name.endsWith('.webp')
        ? 'image/webp'
        : name.endsWith('.gif')
        ? 'image/gif'
        : name.endsWith('.bmp')
        ? 'image/bmp'
        : 'image/jpeg';
    return (bytes: bytes, mimeType: mimeType);
  }

  Future<void> updateBookCover(
    String bookId, {
    required Uint8List bytes,
    required String mimeType,
  }) async {
    final oldCoverId = _items
        .where((item) => item.book.id == bookId)
        .map((item) => item.book.coverAssetId)
        .firstOrNull;
    await repository.setBookCover(bookId, bytes: bytes, mimeType: mimeType);
    if (oldCoverId != null) _removeCover(oldCoverId);
    await reload();
  }

  Future<void> clearBookCover(String bookId) async {
    final oldCoverId = _items
        .where((item) => item.book.id == bookId)
        .map((item) => item.book.coverAssetId)
        .firstOrNull;
    await repository.clearBookCover(bookId);
    if (oldCoverId != null) _removeCover(oldCoverId);
    await reload();
  }

  /// Drops cached/skipped covers whose book is no longer on the shelf
  /// and re-orders the cache so the shelf tail is evicted first.
  void _pruneCoversToShelf() {
    final onShelf = <int>{
      for (final item in _items)
        if (item.book.coverAssetId != null) item.book.coverAssetId!,
    };
    var freedSpace = false;
    for (final id in _coverBytes.keys.toList()) {
      if (!onShelf.contains(id)) {
        _removeCover(id);
        freedSpace = true;
      }
    }
    _budgetSkippedCoverIds.removeWhere((id) => !onShelf.contains(id));
    if (freedSpace) _budgetSkippedCoverIds.clear();
    _reorderCoversToShelf();
  }

  /// Orders [_coverBytes] from shelf tail (evict first) to shelf head.
  void _reorderCoversToShelf() {
    for (final item in _items.reversed) {
      final id = item.book.coverAssetId;
      if (id == null) continue;
      final bytes = _coverBytes.remove(id);
      if (bytes != null) _coverBytes[id] = bytes;
    }
  }

  void _removeCover(int id) {
    final removed = _coverBytes.remove(id);
    if (removed != null) _coverCacheBytes -= removed.length;
  }

  /// Caches [bytes] under [id] within the budget, evicting shelf-tail
  /// covers first. Covers in [protectedIds] (loaded earlier in the same
  /// batch, i.e. nearer the shelf head) are never evicted for a later
  /// one; if the cover still does not fit it is skipped instead.
  /// Returns whether the cover is now cached.
  bool _cacheCover(int id, Uint8List bytes, Set<int> protectedIds) {
    if (bytes.length > maxCoverCacheBytes) {
      _budgetSkippedCoverIds.add(id);
      return false;
    }
    _removeCover(id);
    while (_coverCacheBytes + bytes.length > maxCoverCacheBytes) {
      final victim = _coverBytes.keys
          .where((cachedId) => !protectedIds.contains(cachedId))
          .firstOrNull;
      if (victim == null) {
        _budgetSkippedCoverIds.add(id);
        return false;
      }
      _removeCover(victim);
      _budgetSkippedCoverIds.add(victim);
    }
    _coverBytes[id] = bytes;
    _coverCacheBytes += bytes.length;
    _budgetSkippedCoverIds.remove(id);
    return true;
  }

  /// Loads covers missing from the cache, shelf head first, notifying
  /// after each chunk so artwork fills in progressively. A stale
  /// [generation] (a newer reload/refresh started meanwhile) abandons
  /// the load without touching the newer state.
  Future<void> _loadMissingCovers(
    int generation, {
    int? limit,
    bool notify = true,
  }) async {
    var wanted = <int>[
      for (final item in _items)
        if (item.book.coverAssetId != null &&
            !_coverBytes.containsKey(item.book.coverAssetId) &&
            !_budgetSkippedCoverIds.contains(item.book.coverAssetId))
          item.book.coverAssetId!,
    ];
    if (limit != null && wanted.length > limit) {
      wanted = wanted.sublist(0, limit);
    }
    if (wanted.isEmpty) return;
    // Covers loaded in this batch sit nearer the shelf head than any
    // later one, so they are protected from eviction within the batch.
    final protectedIds = <int>{};
    for (var start = 0; start < wanted.length; start += _coverLoadChunkSize) {
      if (!_isCurrent(generation)) return;
      final chunk = wanted.sublist(
        start,
        start + _coverLoadChunkSize > wanted.length
            ? wanted.length
            : start + _coverLoadChunkSize,
      );
      final Map<int, Uint8List> loaded;
      try {
        loaded = await repository.getAssetBytesForIds(chunk);
      } catch (_) {
        // Covers are decorative: keep the generated covers rather than
        // failing the shelf over artwork.
        return;
      }
      if (!_isCurrent(generation)) return;
      var changed = false;
      for (final id in chunk) {
        final bytes = loaded[id];
        if (bytes == null) continue;
        if (_cacheCover(id, bytes, protectedIds)) {
          protectedIds.add(id);
          changed = true;
        }
      }
      if (changed) {
        _reorderCoversToShelf();
        if (notify) notifyListeners();
      }
    }
  }
}

/// One queued share-intent batch plus the completer its caller is
/// awaiting (see [LibraryController.importNativeFiles]).
class _QueuedImport {
  _QueuedImport(this.files, this.failures);

  final List<PickedBookFile> files;
  final List<PickBatchFailure> failures;
  final Completer<List<ImportOutcome>> completer = Completer();
}

/// User-facing cover-pick failure (oversize / unreadable image).
class CoverPickException implements Exception {
  const CoverPickException(this.message);
  final String message;
  @override
  String toString() => message;
}
