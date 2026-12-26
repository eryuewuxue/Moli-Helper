import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../data/library_repository.dart';
import 'book_source.dart';
import 'source_http.dart';

class BookSourceImportOutcome {
  const BookSourceImportOutcome({required this.added, required this.updated});

  final int added;
  final int updated;

  int get total => added + updated;
  String get summary {
    if (total == 0) return '没有可导入的书源';
    if (added == 0) return '已更新 $updated 个书源';
    if (updated == 0) return '已导入 $added 个书源';
    return '已导入 $added 个书源，更新 $updated 个';
  }
}

/// Persisted list of book sources plus per-source runtime variables.
///
/// Stored in app_settings (no schema migration) so it rides along with the
/// existing full backup. A single app-wide instance is shared by settings,
/// discovery, search and the reader.
class BookSourceStore extends ChangeNotifier {
  BookSourceStore._();

  static final BookSourceStore instance = BookSourceStore._();

  static const sourcesKey = 'book_sources_v1';
  static const variablesKey = 'book_source_variables_v1';
  static const loginInfoKey = 'book_source_login_info_v1';
  static const loginHeaderKey = 'book_source_login_header_v1';
  static const cookiesKey = 'book_source_cookies_v1';
  static const sourceValuesKey = 'book_source_values_v1';
  static const deviceIdKey = 'book_source_device_id_v1';

  LibraryRepository? _repository;
  List<BookSource> _sources = <BookSource>[];
  Map<String, String> _variables = <String, String>{};
  Map<String, String> _loginInfo = <String, String>{};
  Map<String, String> _loginHeader = <String, String>{};
  Map<String, Map<String, String>> _sourceValues =
      <String, Map<String, String>>{};
  String _deviceId = '';
  bool _loaded = false;
  String? _sourceCacheDirectoryPath;

  /// App-private directory for book-source `cache.putFile` entries
  /// (`<documents>/moli_source_cache`), resolved during [reload];
  /// null until then (file cache falls back to the disk envelope).
  String? get sourceCacheDirectoryPath => _sourceCacheDirectoryPath;

  List<BookSource> get all => List.unmodifiable(_sources);
  List<BookSource> get enabledSources =>
      _sources.where((s) => s.enabled).toList(growable: false);
  List<BookSource> get searchableSources =>
      _sources.where((s) => s.enabled && s.hasSearch).toList(growable: false);
  List<BookSource> get exploreSources => _sources
      .where((s) => s.enabled && s.enabledExplore)
      .toList(growable: false);
  bool get loaded => _loaded;
  bool get isEmpty => _sources.isEmpty;

  LibraryRepository? get repository => _repository;

  Future<void> bind(LibraryRepository repository) async {
    _repository = repository;
    await reload();
  }

  Future<void> reload() async {
    final repo = _repository;
    if (repo == null) return;
    if (_sourceCacheDirectoryPath == null) {
      try {
        final documents = await getApplicationDocumentsDirectory();
        _sourceCacheDirectoryPath = '${documents.path}/moli_source_cache';
      } catch (_) {
        // No path_provider (tests): file cache uses its fallback.
      }
    }
    final raw = await repo.getSetting(sourcesKey);
    final list = <BookSource>[];
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              list.add(BookSource(Map<String, dynamic>.from(item)));
            }
          }
        }
      } catch (_) {
        // Corrupt settings must never brick the settings screen; treat as empty.
      }
    }
    _sources = _ordered(list);
    final varsRaw = await repo.getSetting(variablesKey);
    final vars = <String, String>{};
    if (varsRaw != null && varsRaw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(varsRaw);
        if (decoded is Map) {
          for (final e in decoded.entries) {
            vars[e.key.toString()] = e.value.toString();
          }
        }
      } catch (_) {}
    }
    _variables = vars;
    _loginInfo = await _readStringMap(repo, loginInfoKey);
    _loginHeader = await _readStringMap(repo, loginHeaderKey);
    final valuesRaw = await repo.getSetting(sourceValuesKey);
    final values = <String, Map<String, String>>{};
    if (valuesRaw != null && valuesRaw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(valuesRaw);
        if (decoded is Map) {
          for (final e in decoded.entries) {
            if (e.value is Map) {
              final inner = <String, String>{};
              for (final kv in (e.value as Map).entries) {
                inner[kv.key.toString()] = kv.value.toString();
              }
              values[e.key.toString()] = inner;
            }
          }
        }
      } catch (_) {}
    }
    _sourceValues = values;
    final savedDeviceId = (await repo.getSetting(deviceIdKey) ?? '').trim();
    if (savedDeviceId.isNotEmpty) {
      _deviceId = savedDeviceId;
    } else {
      final random = Random.secure();
      final buf = StringBuffer();
      for (var i = 0; i < 16; i++) {
        buf.write(random.nextInt(16).toRadixString(16));
      }
      _deviceId = buf.toString();
      await repo.setSetting(deviceIdKey, _deviceId);
    }
    // Login cookies persist across restarts (Legado CookieStore).
    SourceHttp.cookieJar.restore(await repo.getSetting(cookiesKey));
    SourceHttp.cookieJar.onChanged = (json) {
      final r = _repository;
      if (r != null) {
        // Fire-and-forget: cookie writes must not block requests.
        r.setSetting(cookiesKey, json);
      }
    };
    _loaded = true;
    notifyListeners();
  }

  Future<void> _persist() async {
    final repo = _repository;
    if (repo == null) return;
    await repo.setSetting(
      sourcesKey,
      jsonEncode([for (final s in _sources) s.raw]),
    );
    notifyListeners();
  }

  /// `customOrder` is ascending in Legado; equal/missing values keep the
  /// existing relative order (Dart's [List.sort] is not stable alone).
  List<BookSource> _ordered(List<BookSource> sources) {
    final indexed = <({int index, BookSource source})>[
      for (var i = 0; i < sources.length; i++) (index: i, source: sources[i]),
    ];
    indexed.sort((a, b) {
      final byOrder = a.source.customOrder.compareTo(b.source.customOrder);
      return byOrder != 0 ? byOrder : a.index.compareTo(b.index);
    });
    return <BookSource>[for (final entry in indexed) entry.source];
  }

  /// After an explicit move, normalize all persisted positions to the
  /// current order so duplicates or old legacy indices cannot tie/reorder.
  void _writeCustomOrder() {
    for (var i = 0; i < _sources.length; i++) {
      _sources[i] = _sources[i].copyWith({'customOrder': i});
    }
  }

  Future<Map<String, String>> _readStringMap(
    LibraryRepository repo,
    String key,
  ) async {
    final raw = await repo.getSetting(key);
    final out = <String, String>{};
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final e in decoded.entries) {
            out[e.key.toString()] = e.value.toString();
          }
        }
      } catch (_) {}
    }
    return out;
  }

  Future<void> _persistVariables() async {
    final repo = _repository;
    if (repo == null) return;
    await repo.setSetting(variablesKey, jsonEncode(_variables));
  }

  BookSource? byUrl(String url) {
    for (final s in _sources) {
      if (s.bookSourceUrl == url) return s;
    }
    return null;
  }

  /// Parses [text] as a book source export and merges it into the store.
  ///
  /// A Legado Max `{"sourceUrls": [...]}` wrapper is resolved by
  /// fetching each link (see [_resolveImportedSources]) and
  /// merging everything that came back.
  Future<BookSourceImportOutcome> importText(String text) async {
    final incoming = await _resolveImportedSources(text, depth: 0);
    final existing = <String, int>{
      for (var i = 0; i < _sources.length; i++) _sources[i].key: i,
    };
    var added = 0;
    var updated = 0;
    for (final s in incoming) {
      final idx = existing[s.key];
      if (idx == null) {
        _sources.add(s);
        existing[s.key] = _sources.length - 1;
        added++;
      } else {
        _sources[idx] = s;
        updated++;
      }
    }
    if (added + updated > 0) {
      _sources = _ordered(_sources);
      await _persist();
    }
    return BookSourceImportOutcome(added: added, updated: updated);
  }

  /// Upper bound on links fetched for one `sourceUrls` wrapper:
  /// a hostile or broken wrapper must not fan out unboundedly.
  static const int maxSourceUrlsPerImport = 20;

  /// Resolves import [text] to concrete sources. Plain exports
  /// parse directly; a `{"sourceUrls": [...]}` wrapper fetches
  /// each http/https link (at most [maxSourceUrlsPerImport],
  /// `#requestWithoutUA` suffixes honoured by [SourceHttp]) and
  /// merges the results. One bad link never sinks the rest, but
  /// if nothing at all could be fetched the import fails loudly
  /// instead of silently importing zero sources. Wrappers nested
  /// inside fetched documents resolve one more level, then stop.
  Future<List<BookSource>> _resolveImportedSources(
    String text, {
    required int depth,
  }) async {
    final urls = BookSource.sourceUrlsOf(text);
    if (urls == null) return BookSource.parseJson(text);
    if (urls.isEmpty) {
      throw const FormatException('书源链接列表（sourceUrls）为空，没有可导入的链接');
    }
    if (depth >= 2) {
      throw const FormatException('书源链接列表（sourceUrls）嵌套过深，已停止拉取');
    }
    final limited = urls.take(maxSourceUrlsPerImport).toList(growable: false);
    final out = <BookSource>[];
    var failures = 0;
    Object? lastError;
    for (final url in limited) {
      final uri = Uri.tryParse(url);
      if (uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https') ||
          uri.host.isEmpty) {
        failures++;
        lastError = FormatException('不支持的书源链接：$url');
        continue;
      }
      try {
        final body = await SourceHttp.fetchText(url);
        out.addAll(await _resolveImportedSources(body, depth: depth + 1));
      } catch (e) {
        failures++;
        lastError = e;
      }
    }
    if (out.isEmpty) {
      throw FormatException(
        '书源链接全部拉取失败（共 ${limited.length} 个，失败 $failures 个）'
        '${lastError == null ? '' : '：$lastError'}',
      );
    }
    return out;
  }

  Future<void> addSource(BookSource source) async {
    final idx = _sources.indexWhere((s) => s.key == source.key);
    if (idx >= 0) {
      _sources[idx] = source;
    } else {
      _sources.add(source);
    }
    _sources = _ordered(_sources);
    await _persist();
  }

  Future<void> remove(BookSource source) async {
    _sources.removeWhere((s) => s.key == source.key);
    _variables.remove(source.bookSourceUrl);
    _loginInfo.remove(source.bookSourceUrl);
    _loginHeader.remove(source.bookSourceUrl);
    _sourceValues.remove(source.bookSourceUrl);
    await _persist();
    await _persistVariables();
    await _persistLoginInfo();
    await _persistLoginHeader();
    await _persistSourceValues();
  }

  Future<void> setEnabled(BookSource source, bool enabled) async {
    final idx = _sources.indexWhere((s) => s.key == source.key);
    if (idx < 0) return;
    _sources[idx] = _sources[idx].copyWith({'enabled': enabled});
    await _persist();
  }

  /// 聚合搜索权重（Legado `weight`，越大越靠前，批次5）。
  Future<void> setWeight(BookSource source, int weight) async {
    final idx = _sources.indexWhere((s) => s.key == source.key);
    if (idx < 0) return;
    _sources[idx] = _sources[idx].copyWith({'weight': weight});
    await _persist();
  }

  Future<void> setExploreEnabled(BookSource source, bool enabled) async {
    final idx = _sources.indexWhere((s) => s.key == source.key);
    if (idx < 0) return;
    _sources[idx] = _sources[idx].copyWith({'enabledExplore': enabled});
    await _persist();
  }

  Future<bool> _moveTo(BookSource source, int target) async {
    final idx = _sources.indexWhere((s) => s.key == source.key);
    if (idx < 0) return false;
    final next = target.clamp(0, _sources.length - 1);
    if (idx == next) return true;
    final item = _sources.removeAt(idx);
    _sources.insert(next, item);
    _writeCustomOrder();
    await _persist();
    return true;
  }

  /// Moves a source one slot up without wrapping at the top.
  Future<bool> moveUp(BookSource source) async {
    final idx = _sources.indexWhere((s) => s.key == source.key);
    return idx < 0 ? false : _moveTo(source, idx - 1);
  }

  /// Moves a source one slot down without wrapping at the bottom.
  Future<bool> moveDown(BookSource source) async {
    final idx = _sources.indexWhere((s) => s.key == source.key);
    return idx < 0 ? false : _moveTo(source, idx + 1);
  }

  /// Moves a source to the first position and persists its customOrder.
  Future<bool> moveTop(BookSource source) => _moveTo(source, 0);

  /// Moves a source to the last position and persists its customOrder.
  Future<bool> moveBottom(BookSource source) =>
      _moveTo(source, _sources.length - 1);

  String exportJson({Iterable<BookSource>? only}) {
    final list = only == null ? _sources : only.toList();
    return const JsonEncoder.withIndent('  ')
        .convert([for (final s in list) s.raw]);
  }

  // ---- per-source variables (Legado source.getVariable / setVariable) ----

  String? variable(String sourceUrl) => _variables[sourceUrl];

  Future<void> setVariable(String sourceUrl, String? value) async {
    if (value == null) {
      _variables.remove(sourceUrl);
    } else {
      _variables[sourceUrl] = value;
    }
    await _persistVariables();
  }

  /// Per-source key/value data behind `source.get(key)` / `source.put(key, v)`
  /// (Legado BaseSource.put/get). Persisted with the source settings.
  String sourceValue(String sourceUrl, String key) =>
      _sourceValues[sourceUrl]?[key] ?? '';

  Future<void> setSourceValue(
    String sourceUrl,
    String key,
    String value,
  ) async {
    final map = _sourceValues.putIfAbsent(sourceUrl, () => <String, String>{});
    map[key] = value;
    await _persistSourceValues();
  }

  Future<void> _persistSourceValues() async {
    final repo = _repository;
    if (repo == null) return;
    await repo.setSetting(sourceValuesKey, jsonEncode(_sourceValues));
  }

  /// Stable per-install id for `java.androidId()` (Legado AppConst.androidId).
  String get sourceDeviceId => _deviceId;
}

extension BookSourceLoginInfo on BookSourceStore {
  /// Saved login form values (Legado loginInfo), JSON per source.
  String? loginInfo(String sourceUrl) => _loginInfo[sourceUrl];

  Future<void> setLoginInfo(String sourceUrl, String? value) async {
    if (value == null || value.isEmpty) {
      _loginInfo.remove(sourceUrl);
    } else {
      _loginInfo[sourceUrl] = value;
    }
    await _persistLoginInfo();
  }

  Future<void> _persistLoginInfo() async {
    final repo = _repository;
    if (repo == null) return;
    await repo.setSetting(BookSourceStore.loginInfoKey, jsonEncode(_loginInfo));
  }
}

extension BookSourceLoginHeader on BookSourceStore {
  /// Persisted JSON header map written by `source.putLoginHeader` and
  /// automatically attached to this source's HTTP requests (Legado
  /// BaseSource.getLoginHeader).
  String? loginHeader(String sourceUrl) => _loginHeader[sourceUrl];

  Future<void> setLoginHeader(String sourceUrl, String? value) async {
    final trimmed = value?.trim() ?? '';
    if (trimmed.isEmpty) {
      _loginHeader.remove(sourceUrl);
    } else {
      _loginHeader[sourceUrl] = trimmed;
    }
    await _persistLoginHeader();
  }

  Future<void> _persistLoginHeader() async {
    final repo = _repository;
    if (repo == null) return;
    await repo.setSetting(
      BookSourceStore.loginHeaderKey,
      jsonEncode(_loginHeader),
    );
  }
}
