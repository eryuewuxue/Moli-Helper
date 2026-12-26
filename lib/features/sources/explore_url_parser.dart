import 'dart:convert';

/// One parsed Legado discovery category (`ExploreKind` in legado-E).
///
/// This is intentionally independent of the JavaScript engine and of
/// `SourceCategory`: feed it the already-evaluated `exploreUrl` result and map
/// the returned records to the UI/engine model.
class ExploreUrlKind {
  const ExploreUrlKind({
    required this.title,
    this.url = '',
    this.type = 'url',
    this.action = '',
    this.chars = const <String>[],
    this.defaultValue = '',
    this.viewName = '',
    this.flexGrow,
    this.flexBasisPercent,
    this.wrapBefore = false,
  });

  final String title;
  final String url;
  final String type;
  final String action;
  final List<String> chars;
  final String defaultValue;
  final String viewName;
  final double? flexGrow;
  final double? flexBasisPercent;
  final bool wrapBefore;

  bool get isSelect => type == 'select' || action.isNotEmpty;
}

/// Parses an *already evaluated* `exploreUrl` value.
///
/// Legado first runs `@js:` / `<js>` (that part still belongs to the engine)
/// and then expects a JSON array or a plain-text list. Passing a JSON string,
/// a decoded list, or one decoded map covers both forms and makes malformed
/// input straightforward to unit-test.
///
/// A string starting with `[` is treated as JSON and can throw
/// [FormatException]; callers should surface it like any other bad source
/// rule. Plain text is split on runs of `&&` or line breaks, then each item is
/// `title::url` (`::` itself is optional, matching Legado's
/// `getOrNull(1)` behaviour). Title-only records are kept with an empty URL.
List<ExploreUrlKind> parseExploreUrlValue(Object? value) {
  if (value is String) return parseExploreUrlText(value);
  if (value is List) return _parseJsonList(value);
  if (value is Map) return _parseKindMap(value);
  return const <ExploreUrlKind>[];
}

/// Parses Legado's evaluated `exploreUrl` text. See [parseExploreUrlValue].
List<ExploreUrlKind> parseExploreUrlText(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return const <ExploreUrlKind>[];
  if (text.startsWith('[')) {
    final dynamic decoded = jsonDecode(text);
    if (decoded is! List) {
      throw const FormatException('发现规则 JSON 不是数组');
    }
    return _parseJsonList(decoded);
  }
  final out = <ExploreUrlKind>[];
  for (final part in text.split(RegExp(r'(?:&&|[\r\n])+'))) {
    final item = part.trim();
    if (item.isEmpty) continue;
    final separator = item.indexOf('::');
    final title = (separator < 0 ? item : item.substring(0, separator)).trim();
    final url = separator < 0 ? '' : item.substring(separator + 2).trim();
    if (title.isEmpty) continue;
    out.add(ExploreUrlKind(title: title, url: url));
  }
  return out;
}

List<ExploreUrlKind> _parseJsonList(List<dynamic> list) {
  final out = <ExploreUrlKind>[];
  for (final item in list) {
    if (item is Map) out.addAll(_parseKindMap(item));
  }
  return out;
}

List<ExploreUrlKind> _parseKindMap(Map<dynamic, dynamic> raw) {
  final title = _text(raw['title']);
  if (title.isEmpty) return const <ExploreUrlKind>[];
  final style = raw['style'];
  return <ExploreUrlKind>[
    ExploreUrlKind(
      title: title,
      url: _text(raw['url']),
      type: _text(raw['type']).isEmpty ? 'url' : _text(raw['type']),
      action: _text(raw['action']),
      chars: _parseChars(raw['chars']),
      defaultValue: _text(raw['default']),
      viewName: _text(raw['viewName']),
      flexGrow: style is Map ? _styleNumber(style, 'layout_flexGrow') : null,
      flexBasisPercent: style is Map
          ? _styleNumber(style, 'layout_flexBasisPercent')
          : null,
      wrapBefore:
          style is Map &&
          (style['layout_wrapBefore'] == true ||
              (style['layout_wrapBefore'] ?? '').toString().toLowerCase() ==
                  'true'),
    ),
  ];
}

String _text(Object? value) => (value ?? '').toString().trim();

double? _styleNumber(Map<dynamic, dynamic> style, String key) {
  final value = style[key];
  if (value is num) return value.toDouble();
  return double.tryParse((value ?? '').toString());
}

List<String> _parseChars(Object? raw) {
  final Iterable<dynamic> values;
  if (raw is List) {
    values = raw;
  } else if (raw is String) {
    values = raw.split(RegExp(r'[\n,，]'));
  } else {
    return const <String>[];
  }
  final seen = <String>{};
  return <String>[
    for (final value in values)
      if (_text(value).isNotEmpty && seen.add(_text(value))) _text(value),
  ];
}
