import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../data/database.dart';
import '../../data/library_repository.dart';
import '../../data/storage_migration.dart';
import '../../core/image_format_support.dart';
import '../../import/import_consent.dart';
import '../../import/import_service.dart';
import '../../import/parsed_book.dart';
import 'book_file_picker.dart';
import 'user_error.dart';

enum ShelfFilter { all, reading, unread, finished }

extension ShelfFilterLabel on ShelfFilter {
  String get label {
    switch (this) {
      case ShelfFilter.all:
        return '全部';
      case ShelfFilter.reading:
        return '在读';
      case ShelfFilter.unread:
        return '未读';
      case ShelfFilter.finished:
        return '读完';
    }
  }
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
enum ShelfLayout { grid, list }

/// A user-defined shelf group. Membership lives in app_settings so no
/// destructive database migration is needed and existing libraries keep
/// opening in older builds.
class ShelfGroup {
  const ShelfGroup({required this.id, required this.name});

  final String id;
  final String name;
}

class LibraryController extends ChangeNotifier {
  LibraryController({
    required this.repository,
    required this.importService,
    ImportConsentPrompt? consentPrompt,
  }) : consentPrompt = consentPrompt ?? const NavigatorImportConsentPrompt();

  final LibraryRepository repository;
  final ImportService importService;

  /// Asks the user how an externally supplied book should be imported
  /// (1.1.0): reference the original without copying, copy once, or
  /// cancel. Injectable for tests; defaults to the Editorial dialog.
  final ImportConsentPrompt consentPrompt;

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
  ShelfSort _sort = ShelfSort.recent;
  ShelfLayout _layout = ShelfLayout.grid;
  Set<String> _pinnedIds = {};
  List<ShelfGroup> _groups = const [];
  Map<String, String> _bookGroups = const {};
  String _groupFilter = '';
  bool _prefsLoaded = false;
  String? _continueChapterTitle;
  String? _continueChapterBookId;
  Timer? _queryTimer;

  // Cached derivations, invalidated whenever items/query/filter change.
  // visibleItems/countFor are read several times per shelf build; without
  // caching every keystroke and scroll rebuild re-filtered the whole shelf.
  List<BookShelfItem>? _visibleCache;
  Map<ShelfFilter, int>? _countCache;

  void _invalidateDerived() {
    _visibleCache = null;
    _countCache = null;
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
  ShelfSort get sort => _sort;
  ShelfLayout get layout => _layout;
  List<ShelfGroup> get groups => List.unmodifiable(_groups);
  String get groupFilter => _groupFilter;
  bool isPinned(String bookId) => _pinnedIds.contains(bookId);
  ShelfGroup? groupFor(String bookId) {
    final id = _bookGroups[bookId];
    if (id == null) return null;
    for (final group in _groups) {
      if (group.id == id) return group;
    }
    return null;
  }

  int groupCount(String groupId) =>
      _items.where((item) => _bookGroups[item.book.id] == groupId).length;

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
      ShelfFilter.reading: _items.where((e) => e.isReading).length,
      ShelfFilter.unread: _items.where((e) => e.isUnread).length,
      ShelfFilter.finished: _items.where((e) => e.isFinished).length,
    };
    return cache[filter] ?? 0;
  }

  List<BookShelfItem> get visibleItems {
    final cached = _visibleCache;
    if (cached != null) return cached;
    final q = _query.trim().toLowerCase();
    final filtered = _items.where((item) {
      final matchesFilter = switch (_filter) {
        ShelfFilter.all => true,
        ShelfFilter.reading => item.isReading,
        ShelfFilter.unread => item.isUnread,
        ShelfFilter.finished => item.isFinished,
      };
      if (!matchesFilter) return false;
      if (_groupFilter.isNotEmpty &&
          _bookGroups[item.book.id] != _groupFilter) {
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
    final aOpened = a.book.lastOpenedAt ?? -1;
    final bOpened = b.book.lastOpenedAt ?? -1;
    if (aOpened != bOpened) return bOpened.compareTo(aOpened);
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
  static const _pinnedSettingKey = 'shelf_pinned_ids_v1';
  static const _groupsSettingKey = 'shelf_groups_v1';
  static const _bookGroupsSettingKey = 'shelf_book_groups_v1';

  Future<void> _loadShelfPrefs() async {
    if (_prefsLoaded) return;
    _prefsLoaded = true;
    try {
      final sortName = await repository.getSetting(_sortSettingKey);
      _sort = ShelfSort.values.firstWhere(
        (e) => e.name == sortName,
        orElse: () => ShelfSort.recent,
      );
      final layoutName = await repository.getSetting(_layoutSettingKey);
      _layout = ShelfLayout.values.firstWhere(
        (e) => e.name == layoutName,
        orElse: () => ShelfLayout.grid,
      );
      final pinnedRaw = await repository.getSetting(_pinnedSettingKey);
      if (pinnedRaw != null && pinnedRaw.isNotEmpty) {
        final decoded = jsonDecode(pinnedRaw);
        if (decoded is List) {
          _pinnedIds = {
            for (final e in decoded)
              if (e is String) e,
          };
        }
      }
      final groupsRaw = await repository.getSetting(_groupsSettingKey);
      if (groupsRaw != null && groupsRaw.isNotEmpty) {
        final decoded = jsonDecode(groupsRaw);
        if (decoded is List) {
          _groups = [
            for (final row in decoded)
              if (row is Map && row['id'] is String && row['name'] is String)
                ShelfGroup(
                  id: row['id'] as String,
                  name: row['name'] as String,
                ),
          ];
        }
      }
      final assignmentsRaw = await repository.getSetting(_bookGroupsSettingKey);
      if (assignmentsRaw != null && assignmentsRaw.isNotEmpty) {
        final decoded = jsonDecode(assignmentsRaw);
        if (decoded is Map) {
          _bookGroups = {
            for (final entry in decoded.entries)
              if (entry.key is String && entry.value is String)
                entry.key as String: entry.value as String,
          };
        }
      }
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

  void togglePin(String bookId) {
    if (!_pinnedIds.remove(bookId)) _pinnedIds.add(bookId);
    _invalidateDerived();
    notifyListeners();
    _persistSetting(_pinnedSettingKey, jsonEncode(_pinnedIds.toList()));
  }

  void setGroupFilter(String groupId) {
    if (_groupFilter == groupId) return;
    _groupFilter = groupId;
    _invalidateDerived();
    notifyListeners();
  }

  void addGroup(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    final id = 'g${DateTime.now().microsecondsSinceEpoch}';
    _groups = [..._groups, ShelfGroup(id: id, name: trimmed)];
    _saveGroups();
    notifyListeners();
  }

  void renameGroup(String id, String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    _groups = [
      for (final group in _groups)
        if (group.id == id) ShelfGroup(id: group.id, name: trimmed) else group,
    ];
    _saveGroups();
    notifyListeners();
  }

  void deleteGroup(String id) {
    _groups = _groups.where((group) => group.id != id).toList();
    _bookGroups = {
      for (final entry in _bookGroups.entries)
        if (entry.value != id) entry.key: entry.value,
    };
    if (_groupFilter == id) _groupFilter = '';
    _saveGroups();
    _persistSetting(_bookGroupsSettingKey, jsonEncode(_bookGroups));
    _invalidateDerived();
    notifyListeners();
  }

  void assignBookToGroup(String bookId, String? groupId) {
    final next = {..._bookGroups};
    if (groupId == null) {
      next.remove(bookId);
    } else {
      next[bookId] = groupId;
    }
    _bookGroups = next;
    _persistSetting(_bookGroupsSettingKey, jsonEncode(_bookGroups));
    _invalidateDerived();
    notifyListeners();
  }

  void _saveGroups() {
    _persistSetting(
      _groupsSettingKey,
      jsonEncode([
        for (final group in _groups) {'id': group.id, 'name': group.name},
      ]),
    );
  }

  /// Loads the continue card's chapter title in the background;
  /// the card renders without it until this lands.
  Future<void> _loadContinueChapter() async {
    final item = continueItem;
    if (item == null) {
      _continueChapterTitle = null;
      _continueChapterBookId = null;
      return;
    }
    if (_continueChapterBookId == item.book.id &&
        _continueChapterTitle != null) {
      return;
    }
    try {
      final stats = await repository.bookDetailStats(item.book.id);
      if (_disposed) return;
      // Only publish if the continue book is still the same one.
      if (continueItem?.book.id != item.book.id) return;
      _continueChapterBookId = item.book.id;
      _continueChapterTitle = stats.currentChapterTitle;
      notifyListeners();
    } catch (_) {
      // Decorative line; the card works without it.
    }
  }

  bool _reconciled = false;

  Future<void> init() async {
    await reload(showSpinner: true);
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
      final legacy = await migration.cleanupLegacyCopies(
        booksDirectory: booksDir,
      );
      legacyKeptEpubCopies = legacy.keptEpubCopies;
      notifyListeners();
      if (compressed.chaptersCompressed > 0 || legacy.deletedFiles > 0) {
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

  Future<void> reload({bool showSpinner = false}) async {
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
      _items = items;
      _invalidateDerived();
      _pruneCoversToShelf();
      _loadError = null;
      _loading = false;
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
    unawaited(_loadContinueChapter());
    await _loadMissingCovers(generation);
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

  /// Imports one picked/shared document (1.1.0 consent flow). The native
  /// side now only hands over pending candidates (URI + referenceable
  /// flag; no grant taken, nothing copied): we ask the user first, then
  /// either persist the read grant and reference the original EPUB in
  /// place, or copy once into app storage.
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
      final outcome = await importService.importNativeFile(
        file: File(file.path),
        displayName: file.name,
        booksDirectory: booksDir,
        progressIndex: progressIndex,
        progressTotal: progressTotal,
        onProgress: _onImportProgress,
      );
      if (file.copyFallback && outcome.isSuccess && outcome.bookId != null) {
        // Legacy grant-refused EPUB copied as a last resort: say so, with
        // the size, and point at the release path (1.0.8).
        final mb = (file.size / 1048576).toStringAsFixed(1);
        return ImportOutcome.imported(
          bookId: outcome.bookId!,
          title: outcome.title!,
          message:
              '该位置无法长期授权，已复制到应用内存储导入（约 $mb MB）；'
              '可在设置中重新选择原文件，改为直接引用并释放副本',
        );
      }
      return outcome;
    } catch (_) {
      return const ImportOutcome.failed(
        '这本书导入时应用内处理出错，请重试；若反复出现，请把文件保存到本地存储后再导入',
        failureKind: BookImportFailureKind.unknown,
      );
    }
  }

  /// Consent-first import for a pending candidate. Only EPUB can be read
  /// in place over a persisted URI; TXT/Markdown/MOBI/AZW3 are parsed
  /// into the shelf once and never leave a copy behind, so the dialog
  /// just explains that instead of asking for a long-lived grant.
  Future<ImportOutcome?> _importPending(
    PickedBookFile file,
    Directory booksDir, {
    int progressIndex = 1,
    int progressTotal = 1,
  }) async {
    // Already granted (shared before, or picked again): reference
    // directly, without a second prompt or permission request (1.1.0).
    if (file.referenceable && file.persistable) {
      return importService.importReferencedBook(
        uri: file.uri,
        displayName: file.name,
        booksDirectory: booksDir,
        progressIndex: progressIndex,
        progressTotal: progressTotal,
        onProgress: _onImportProgress,
      );
    }
    final choice = await consentPrompt.ask(
      ImportConsentRequest(
        name: file.name,
        sizeBytes: file.size,
        referenceable: file.referenceable,
        index: progressIndex,
        total: progressTotal,
      ),
    );
    switch (choice) {
      case ImportConsentChoice.cancel:
        return null;
      case ImportConsentChoice.copy:
        return _importByCopy(
          file,
          booksDir,
          progressIndex: progressIndex,
          progressTotal: progressTotal,
        );
      case ImportConsentChoice.importInPlace:
        // TXT parses from the fd into SQLite; Markdown/MOBI/AZW3 read a
        // temp copy and delete it. Neither path keeps a copy or a grant.
        return importService.importReferencedBook(
          uri: file.uri,
          displayName: file.name,
          booksDirectory: booksDir,
          progressIndex: progressIndex,
          progressTotal: progressTotal,
          onProgress: _onImportProgress,
        );
      case ImportConsentChoice.reference:
        final granted = await NativeBookPicker.takePersistable(file.uri);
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
        // The document provider refused a persistable grant: never fail
        // silently; copy once and say so explicitly (1.1.0).
        return _importByCopy(
          file,
          booksDir,
          progressIndex: progressIndex,
          progressTotal: progressTotal,
          grantRefused: true,
        );
    }
  }

  /// Copies a pending URI once through the native temp-file channel and
  /// imports that copy (user chose 「复制一份」, or the provider refused a
  /// persistable grant). An EPUB copy stays in app storage and is listed
  /// under Settings → release-copy, so the message says so with its size.
  Future<ImportOutcome> _importByCopy(
    PickedBookFile file,
    Directory booksDir, {
    int progressIndex = 1,
    int progressTotal = 1,
    bool grantRefused = false,
  }) async {
    final path = await importService.sourceAccess.copyToTemp(
      file.uri,
      file.name,
    );
    if (path == null) {
      return const ImportOutcome.failed(
        '无法读取所选文件，可能已被移动或授权已失效，请重新选择文件',
        failureKind: BookImportFailureKind.unreadable,
      );
    }
    final outcome = await importService.importNativeFile(
      file: File(path),
      displayName: file.name,
      booksDirectory: booksDir,
      progressIndex: progressIndex,
      progressTotal: progressTotal,
      onProgress: _onImportProgress,
    );
    if (outcome.isSuccess && outcome.bookId != null) {
      final mb = (file.size / 1048576).toStringAsFixed(1);
      // Whether a copy was actually kept in app storage depends on the
      // format/size (a large EPUB is moved into books/<digest>.epub; a
      // small one is parsed into SQLite and the incoming copy deleted).
      // Say only what is true and point at the release path only when a
      // copy is really there (1.1.0).
      final book = await repository.getBook(outcome.bookId!);
      final source = book?.sourcePath;
      final keptCopy =
          source != null &&
          source.isNotEmpty &&
          !importService.sourceAccess.isExternalReference(source);
      final String message;
      if (grantRefused) {
        message = keptCopy
            ? '该位置无法长期授权，已改为复制一份到应用内（约 $mb MB）；'
                  '可在设置中重新选择原文件，改为直接引用并释放副本'
            : '该位置无法长期授权，已改为读入书架（约 $mb MB）；之后不再需要原文件';
      } else {
        message = keptCopy
            ? '已复制一份到应用内（约 $mb MB）；'
                  '可在设置中重新选择原文件，改为直接引用并释放副本'
            : '已复制并读入书架（约 $mb MB）；之后不再需要原文件';
      }
      return ImportOutcome.imported(
        bookId: outcome.bookId!,
        title: outcome.title!,
        message: message,
      );
    }
    return outcome;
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

  /// Legacy EPUB copies kept by storage migration, awaiting the
  /// user re-selecting each file externally so the app-private
  /// copy can be replaced by a reference and deleted. Surfaced
  /// in Settings (1.0.6 acceptance fix).
  List<({String bookId, String title, String path, int bytes})>
  legacyKeptEpubCopies = const [];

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
      // Consent-first (1.1.0): the picker only hands over a candidate.
      if (!file.referenceable) {
        return '只有 EPUB 支持直接引用原文件；其他格式导入时不保留副本，无需重新关联';
      }
      if (!file.persistable) {
        final choice = await consentPrompt.ask(
          ImportConsentRequest(
            name: file.name,
            sizeBytes: file.size,
            referenceable: true,
            rebind: true,
          ),
        );
        if (choice != ImportConsentChoice.reference) return '已取消重新选择';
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
    legacyKeptEpubCopies = [
      for (final copy in legacyKeptEpubCopies)
        if (copy.bookId != bookId) copy,
    ];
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
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'TXT / EPUB 电子书',
            extensions: ['txt', 'epub'],
            uniformTypeIdentifiers: [
              'public.plain-text',
              'org.idpf.epub-container',
            ],
          ),
        ],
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
    // A fallback copy made by this import (or a copy released by
    // re-importing the original) must show up in Settings without
    // waiting for the next launch's migration pass (1.0.8).
    try {
      legacyKeptEpubCopies = await StorageMigration(repository)
          .keptEpubCopies();
    } catch (_) {
      // Best effort; the startup pass refreshes it too.
    }
    notifyListeners();
    unawaited(_loadContinueChapter());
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

  Future<void> deleteBook(String bookId) async {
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
    if (_pinnedIds.remove(bookId)) {
      _persistSetting(_pinnedSettingKey, jsonEncode(_pinnedIds.toList()));
    }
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
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: '封面图片',
          extensions: [
            'jpg',
            'jpeg',
            'png',
            'webp',
            'gif',
            'bmp',
            'avif',
            'heic',
            'heif',
          ],
          mimeTypes: [
            'image/jpeg',
            'image/png',
            'image/webp',
            'image/gif',
            'image/bmp',
            'image/avif',
            'image/heic',
            'image/heif',
          ],
        ),
      ],
    );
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
  Future<void> _loadMissingCovers(int generation) async {
    final wanted = <int>[
      for (final item in _items)
        if (item.book.coverAssetId != null &&
            !_coverBytes.containsKey(item.book.coverAssetId) &&
            !_budgetSkippedCoverIds.contains(item.book.coverAssetId))
          item.book.coverAssetId!,
    ];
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
        notifyListeners();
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
