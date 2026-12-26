import 'dart:convert';

/// A Legado (阅读) book source definition.
///
/// We keep the original JSON map intact (so round-tripping an import/export
/// never loses fields written by other Legado clients) and expose the small,
/// stable subset of fields the in-app engine understands.
class BookSource {
  BookSource(this.raw);

  final Map<String, dynamic> raw;

  String _s(String key) => (raw[key] ?? '').toString().trim();

  String get bookSourceName => _s('bookSourceName');

  /// Legado allows a trailing "##note" comment on the URL. It is not part of
  /// the address.
  String get rawBookSourceUrl => _s('bookSourceUrl');
  String get bookSourceUrl => rawBookSourceUrl.split('##').first.trim();
  String get comment {
    final i = rawBookSourceUrl.indexOf('##');
    return i < 0 ? '' : rawBookSourceUrl.substring(i + 2).trim();
  }

  String get bookSourceGroup => _s('bookSourceGroup');
  int get bookSourceType =>
      raw['bookSourceType'] is num ? (raw['bookSourceType'] as num).toInt() : 0;
  bool get isTextSource => bookSourceType == 0;
  bool get enabled => raw['enabled'] != false;

  /// Legado's `enabledExplore` defaults to `true`: older exports often
  /// omit the field and rely on [exploreUrl] alone to opt in. An explicit
  /// `false` still disables discovery, and a source without a rule is
  /// never discoverable.
  bool get enabledExplore =>
      raw['enabledExplore'] != false && exploreUrl.isNotEmpty;

  /// Persisted position used by Legado's source management. Missing or
  /// malformed values use its int default, zero; lower numbers come first.
  int get customOrder {
    final value = raw['customOrder'];
    if (value is num) return value.toInt();
    return int.tryParse((value ?? '').toString().trim()) ?? 0;
  }

  bool get hasSearch => searchUrl.isNotEmpty;

  String get searchUrl => _s('searchUrl');
  String get exploreUrl => _s('exploreUrl');
  String get jsLib => (raw['jsLib'] ?? '').toString();

  /// Legado login metadata. Unknown fields stay untouched in [raw]; these
  /// accessers only let the UI discover that a source ships a login panel.
  String get loginUrl => _s('loginUrl');
  String get loginUi {
    final value = raw['loginUi'];
    if (value == null) return '';
    if (value is String) return value.trim();
    try {
      return jsonEncode(value);
    } catch (_) {
      return '';
    }
  }

  String get loginUiConfig {
    final value = raw['loginUiConfig'];
    if (value == null) return '';
    if (value is String) return value.trim();
    try {
      return jsonEncode(value);
    } catch (_) {
      return '';
    }
  }

  String get loginCheckJs => _s('loginCheckJs');

  /// Legado `enabledCookieJar` (default on): when off, this
  /// source neither sends nor stores cookies.
  bool get enabledCookieJar => raw['enabledCookieJar'] != false;

  /// `loginUrl` is either a web login page (http/https, opened
  /// in a WebView in Legado/Sigma) or a JS script defining the
  /// login functions that loginUi button actions call.
  bool get loginUrlIsWebPage {
    final uri = Uri.tryParse(loginUrl);
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.hasAuthority &&
        !loginUrl.contains('function') &&
        !loginUrl.contains('@js:');
  }

  bool get loginUrlIsScript => loginUrl.isNotEmpty && !loginUrlIsWebPage;

  /// Legado per-source response budget in milliseconds (0 = unset).
  int get respondTimeMs {
    final v = raw['respondTime'];
    return v is num ? v.toInt() : 0;
  }

  /// Whether the source declares any login metadata. Many
  /// sources keep the whole flow in jsLib and only ship
  /// `loginCheckJs` (no loginUrl/loginUi) — those still have
  /// a login, so they count here.
  bool get supportsLogin =>
      loginUrl.isNotEmpty ||
      loginUi.isNotEmpty ||
      loginUiConfig.isNotEmpty ||
      loginCheckJs.isNotEmpty;

  Map<String, String> get header {
    final h = raw['header'];
    if (h is Map) {
      return {
        for (final e in h.entries)
          if (e.key.toString().trim().isNotEmpty)
            e.key.toString().trim(): e.value.toString(),
      };
    }
    if (h is String && h.trim().startsWith('{')) {
      try {
        final decoded = jsonDecode(h);
        if (decoded is Map) {
          return {
            for (final e in decoded.entries)
              e.key.toString(): e.value.toString(),
          };
        }
      } catch (_) {}
    }
    return const {};
  }

  static const Map<String, String> _ruleGroups = {
    'search': 'ruleSearch',
    'explore': 'ruleExplore',
    'bookInfo': 'ruleBookInfo',
    'toc': 'ruleToc',
    'content': 'ruleContent',
  };

  Map<String, dynamic>? _group(String group) {
    final g = raw[group] ?? raw[_ruleGroups[group] ?? ''];
    if (g is Map) return Map<String, dynamic>.from(g);
    // Legado accepts a JSON object encoded as a string for the rule
    // groups (common in hand-written and old exported sources).
    if (g is String) {
      final text = g.trim();
      if (!text.startsWith('{')) return null;
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } on FormatException {
        // A malformed rule group behaves like a missing one, as before.
      }
    }
    return null;
  }

  String rule(String group, String field) {
    final g = _group(group);
    return g == null ? '' : (g[field] ?? '').toString();
  }

  Map<String, dynamic> ruleMap(String group) {
    return _group(group) ?? const {};
  }

  /// The identity used for de-duplicating imports: the URL without comment.
  String get key => bookSourceUrl.isEmpty ? bookSourceName : bookSourceUrl;

  Map<String, dynamic> toJson() => raw;

  /// A copy with field overrides applied (used for enable toggles).
  BookSource copyWith(Map<String, dynamic> overrides) =>
      BookSource({...raw, ...overrides});

  static List<BookSource> parseJson(String text) {
    final trimmed = text.replaceFirst('\uFEFF', '').trim();
    if (trimmed.isEmpty) {
      throw const FormatException('书源文件为空');
    }
    final List<dynamic> list;
    if (trimmed.startsWith('[')) {
      final decoded = jsonDecode(trimmed);
      if (decoded is! List) throw const FormatException('不是有效的书源 JSON');
      list = decoded;
    } else if (trimmed.startsWith('{')) {
      final decoded = jsonDecode(trimmed);
      if (decoded is List) {
        list = decoded;
      } else if (decoded is Map && decoded.containsKey('bookSourceUrl')) {
        list = [decoded];
      } else if (decoded is Map) {
        // Some exports wrap the array in an object.
        final inner =
            decoded['sources'] ?? decoded['data'] ?? decoded['bookSources'];
        if (inner is List) {
          list = inner;
        } else {
          throw const FormatException('不是有效的书源 JSON');
        }
      } else {
        throw const FormatException('不是有效的书源 JSON');
      }
    } else {
      throw const FormatException('不是有效的书源 JSON');
    }
    final out = <BookSource>[];
    for (final item in list) {
      if (item is! Map) continue;
      final map = Map<String, dynamic>.from(item);
      if ((map['bookSourceUrl'] ?? '').toString().trim().isEmpty) continue;
      out.add(BookSource(map));
    }
    if (out.isEmpty) {
      throw const FormatException('没有找到可用的书源（缺少 bookSourceUrl）');
    }
    return out;
  }
}
