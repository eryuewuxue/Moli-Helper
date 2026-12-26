import 'dart:convert';

import 'replace_rule.dart';
import 'source_http.dart';
import 'source_store.dart';

/// `legado://import/{type}?src={url}` deep-link import (批次6 P2),
/// plus the legacy `yuedu://booksource/importonline?src={url}`.
///
/// Supported types: `bookSource`, `replaceRule`, `auto` (sniffed
/// from the payload). Other Legado types (rssSource, httpTTS,
/// theme, readConfig, dictRule, textTocRule, addToBookshelf) parse
/// but report as unsupported — Moli has no such subsystems, and
/// silently dropping them would look like a successful import.
///
/// Safety: a deep link never imports by itself. The UI confirms
/// with the user first (the link names an arbitrary network URL
/// whose payload contains executable source JS), then
/// [executeLegadoImport] fetches through the guarded HTTP stack.
enum LegadoImportType {
  bookSource('书源'),
  replaceRule('替换净化规则'),
  auto('书源或替换规则'),
  unsupported('暂不支持的类型');

  const LegadoImportType(this.label);
  final String label;
}

class LegadoImportLink {
  const LegadoImportLink({
    required this.type,
    required this.rawType,
    required this.srcUrl,
  });

  final LegadoImportType type;

  /// Type segment as authored (`bookSource`, `rssSource`, …).
  final String rawType;

  /// Payload URL; always http/https (validated at parse time).
  final String srcUrl;

  bool get isSupported => type != LegadoImportType.unsupported;

  String get typeLabel => switch (type) {
    LegadoImportType.bookSource => '书源',
    LegadoImportType.replaceRule => '替换净化规则',
    LegadoImportType.auto => '书源或替换规则',
    LegadoImportType.unsupported => rawType,
  };
}

/// Parses a deep link, or returns null when it is not a Legado
/// import link / has no usable http(s) `src`.
LegadoImportLink? parseLegadoImportLink(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  final uri = Uri.tryParse(text);
  if (uri == null) return null;
  final scheme = uri.scheme.toLowerCase();
  String? rawType;
  if (scheme == 'legado') {
    // legado://import/{type}?src=…
    if (uri.host.toLowerCase() != 'import') return null;
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return null;
    rawType = segments.first;
  } else if (scheme == 'yuedu') {
    // yuedu://booksource/importonline?src=…
    if (uri.host.toLowerCase() != 'booksource') return null;
    rawType = 'bookSource';
  } else {
    return null;
  }
  final src = _srcParameter(text, uri);
  if (src == null || src.isEmpty) return null;
  final srcUri = Uri.tryParse(src);
  if (srcUri == null ||
      (srcUri.scheme != 'http' && srcUri.scheme != 'https') ||
      srcUri.host.isEmpty) {
    return null;
  }
  final type = switch (rawType) {
    'bookSource' => LegadoImportType.bookSource,
    'replaceRule' => LegadoImportType.replaceRule,
    'auto' => LegadoImportType.auto,
    _ => LegadoImportType.unsupported,
  };
  return LegadoImportLink(type: type, rawType: rawType, srcUrl: src);
}

/// Extracts `src=…`. Links in the wild often leave the payload URL
/// unencoded (its own `&`/`?` intact), so everything after the
/// first `src=` is taken, then percent-decoded once when encoded.
String? _srcParameter(String text, Uri uri) {
  final queryAt = text.indexOf('?');
  if (queryAt < 0) return null;
  final query = text.substring(queryAt + 1);
  final match = RegExp(r'(?:^|&)src=').firstMatch(query);
  if (match == null) return uri.queryParameters['src']?.trim();
  var value = query.substring(match.end).trim();
  // A following known parameter only ends the value when the src
  // itself was properly encoded (no raw & inside an encoded URL).
  if (value.contains('%26') || !value.contains('&')) {
    final amp = value.indexOf('&');
    if (amp >= 0) value = value.substring(0, amp);
  }
  try {
    value = Uri.decodeComponent(value);
  } catch (_) {
    // Keep the raw value; URL validation happens in the caller.
  }
  return value.trim();
}

/// Sniffs an `auto` payload: book sources carry `bookSourceUrl`,
/// replace rules carry `pattern`.
LegadoImportType sniffLegadoPayload(String text) {
  try {
    final decoded = jsonDecode(text.trim());
    final items = decoded is List
        ? decoded
        : decoded is Map
        ? <dynamic>[decoded]
        : const <dynamic>[];
    for (final item in items) {
      if (item is! Map) continue;
      if ((item['bookSourceUrl'] ?? '').toString().trim().isNotEmpty) {
        return LegadoImportType.bookSource;
      }
      if ((item['pattern'] ?? '').toString().isNotEmpty) {
        return LegadoImportType.replaceRule;
      }
    }
  } catch (_) {}
  return LegadoImportType.unsupported;
}

/// Fetches and imports one confirmed deep link. Returns a
/// user-readable summary. [fetchText] is injectable for tests.
Future<String> executeLegadoImport(
  LegadoImportLink link, {
  Future<String> Function(String url)? fetchText,
}) async {
  if (!link.isSupported) {
    throw FormatException('暂不支持导入「${link.rawType}」类型');
  }
  final body = await (fetchText ?? SourceHttp.fetchText)(link.srcUrl);
  var type = link.type;
  if (type == LegadoImportType.auto) {
    type = sniffLegadoPayload(body);
    if (type == LegadoImportType.unsupported) {
      throw const FormatException('链接内容不是可识别的书源或替换规则');
    }
  }
  switch (type) {
    case LegadoImportType.bookSource:
      final outcome = await BookSourceStore.instance.importText(body);
      return outcome.summary;
    case LegadoImportType.replaceRule:
      final count = await ReplaceRuleStore.instance.importLegadoRules(body);
      return count == 0 ? '没有可导入的替换规则' : '已导入 $count 条替换净化规则';
    case LegadoImportType.auto:
    case LegadoImportType.unsupported:
      throw const FormatException('链接内容不是可识别的书源或替换规则');
  }
}
