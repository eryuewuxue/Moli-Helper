import 'dart:convert';

/// The JSONPath subset used by Legado book sources.
///
/// Jayway JSONPath is the reference implementation used by legado-E.  This
/// evaluator deliberately returns the raw JSON values (maps, lists, scalars);
/// turning a result into a rule string is done by [queryString].
class LegadoJsonPath {
  LegadoJsonPath._();

  static List<dynamic> query(dynamic root, String path, {dynamic current}) {
    var p = path.trim();
    if (p.toLowerCase().startsWith('@json:')) p = p.substring(6).trim();
    if (p.isEmpty) return <dynamic>[current ?? root];
    final engine = _JsonPathEvaluator(root: root, current: current);
    return engine.evaluate(p);
  }

  /// Implements `AnalyzeByJSonPath.getString`: a top-level JSON list is
  /// joined by a newline.  (The old engine returned only the first hit.)
  static String queryString(dynamic root, String path, {dynamic current}) {
    final values = query(root, path, current: current);
    return values.map(_stringifyAtom).join('\n');
  }

  static String _stringifyAtom(dynamic value) {
    if (value == null) return 'null';
    if (value is String) return value;
    if (value is num || value is bool) return value.toString();
    try {
      return jsonEncode(value);
    } catch (_) {
      return value.toString();
    }
  }
}

class _JsonPathEvaluator {
  _JsonPathEvaluator({required this.root, this.current});

  final dynamic root;
  final dynamic current;

  List<dynamic> evaluate(String source) {
    var path = source.trim();
    if (path.isEmpty) return <dynamic>[root];
    var nodes = <dynamic>[];
    var i = 0;
    if (path.startsWith(r'$')) {
      nodes = <dynamic>[root];
      i = 1;
    } else if (path.startsWith('@')) {
      nodes = <dynamic>[current ?? root];
      i = 1;
    } else {
      nodes = <dynamic>[root];
    }

    while (i < path.length && nodes.isNotEmpty) {
      final ch = path[i];
      if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') {
        i++;
        continue;
      }
      if (path.startsWith('..', i)) {
        i += 2;
        if (i >= path.length) break;
        if (path[i] == '*') {
          final all = <dynamic>[];
          for (final node in nodes) {
            _collectDescendantValues(node, all);
          }
          nodes = all;
          i++;
          continue;
        }
        if (path[i] == '[') {
          final close = _closingBracket(path, i);
          if (close < 0) break;
          final token = path.substring(i + 1, close).trim();
          final candidates = <dynamic>[];
          for (final node in nodes) {
            _collectSelfAndDescendants(node, candidates);
          }
          nodes = _applyBracket(candidates, token);
          i = close + 1;
          continue;
        }
        final nameStart = i;
        while (i < path.length && path[i] != '.' && path[i] != '[') {
          i++;
        }
        final name = _unescapeName(path.substring(nameStart, i).trim());
        final found = <dynamic>[];
        for (final node in nodes) {
          _collectNamed(node, name, found);
        }
        nodes = found;
        continue;
      }
      if (ch == '.') {
        i++;
        if (i >= path.length) break;
        if (path[i] == '*') {
          nodes = _childValues(nodes);
          i++;
          continue;
        }
        final nameStart = i;
        while (i < path.length && path[i] != '.' && path[i] != '[') {
          if (path[i] == r'\' && i + 1 < path.length) {
            i += 2;
          } else {
            i++;
          }
        }
        final name = _unescapeName(path.substring(nameStart, i));
        nodes = _childrenNamed(nodes, name);
        continue;
      }
      if (ch == '[') {
        final close = _closingBracket(path, i);
        if (close < 0) break;
        final token = path.substring(i + 1, close).trim();
        nodes = _applyBracket(nodes, token);
        i = close + 1;
        continue;
      }
      // A rootless path (`data.items[0]`) is accepted as a convenience.
      final nameStart = i;
      while (i < path.length && path[i] != '.' && path[i] != '[') {
        i++;
      }
      final name = _unescapeName(path.substring(nameStart, i).trim());
      if (name.isNotEmpty) nodes = _childrenNamed(nodes, name);
    }
    return nodes;
  }

  List<dynamic> _applyBracket(List<dynamic> nodes, String token) {
    if (token.isEmpty) return nodes;
    if (token == '*') return _childValues(nodes);
    if (token.startsWith('?')) return _filter(nodes, token.substring(1));

    final parts = _splitTopLevel(token, ',');
    if (parts.length > 1) {
      final out = <dynamic>[];
      for (final part in parts) {
        out.addAll(_applyBracket(nodes, part.trim()));
      }
      return out;
    }

    final slice = _parseSlice(token);
    if (slice != null) {
      final out = <dynamic>[];
      for (final node in nodes) {
        if (node is List) out.addAll(_sliceList(node, slice));
      }
      return out;
    }

    // A union with one item still has union semantics, but applying a single
    // selector gives the same result.
    final key = _quotedKey(token);
    if (key != null) return _childrenNamed(nodes, key);
    final index = int.tryParse(token);
    if (index != null) {
      final out = <dynamic>[];
      for (final node in nodes) {
        if (node is List) {
          final at = index < 0 ? node.length + index : index;
          if (at >= 0 && at < node.length) out.add(node[at]);
        }
      }
      return out;
    }
    return const <dynamic>[];
  }

  static List<dynamic> _childValues(List<dynamic> nodes) {
    final out = <dynamic>[];
    for (final node in nodes) {
      if (node is Map) {
        out.addAll(node.values);
      } else if (node is List) {
        out.addAll(node);
      }
    }
    return out;
  }

  static List<dynamic> _childrenNamed(List<dynamic> nodes, String name) {
    final out = <dynamic>[];
    for (final node in nodes) {
      if (node is Map && node.containsKey(name)) out.add(node[name]);
    }
    return out;
  }

  static void _collectDescendantValues(dynamic node, List<dynamic> out) {
    if (node is Map) {
      for (final value in node.values) {
        out.add(value);
        _collectDescendantValues(value, out);
      }
    } else if (node is List) {
      for (final value in node) {
        out.add(value);
        _collectDescendantValues(value, out);
      }
    }
  }

  static void _collectSelfAndDescendants(dynamic node, List<dynamic> out) {
    out.add(node);
    _collectDescendantValues(node, out);
  }

  static void _collectNamed(dynamic node, String name, List<dynamic> out) {
    if (node is Map) {
      if (node.containsKey(name)) out.add(node[name]);
      for (final value in node.values) {
        _collectNamed(value, name, out);
      }
    } else if (node is List) {
      for (final value in node) {
        _collectNamed(value, name, out);
      }
    }
  }

  static String _unescapeName(String name) {
    return name.replaceAllMapped(RegExp(r'\\(.)'), (m) => m.group(1)!);
  }

  static String? _quotedKey(String token) {
    if (token.length < 2) return null;
    final quote = token[0];
    if (quote != "'" && quote != '"') return null;
    if (token[token.length - 1] != quote) return null;
    final StringBuffer out = StringBuffer();
    for (var i = 1; i < token.length - 1; i++) {
      final ch = token[i];
      if (ch != r'\' || i + 1 >= token.length - 1) {
        out.write(ch);
        continue;
      }
      i++;
      final escaped = token[i];
      switch (escaped) {
        case 'n':
          out.write('\n');
        case 'r':
          out.write('\r');
        case 't':
          out.write('\t');
        case 'b':
          out.write('\b');
        case 'f':
          out.write('\f');
        default:
          out.write(escaped);
      }
    }
    return out.toString();
  }

  static _JsonSlice? _parseSlice(String token) {
    if (!token.contains(':')) return null;
    final bits = token.split(':');
    if (bits.length < 2 || bits.length > 3) return null;
    int? number(String s) {
      final t = s.trim();
      if (t.isEmpty) return null;
      return int.tryParse(t);
    }

    final start = number(bits[0]);
    final end = number(bits[1]);
    final step = bits.length == 3 ? number(bits[2]) : 1;
    if (step == null || step == 0) return null;
    return _JsonSlice(start, end, step);
  }

  static List<dynamic> _sliceList(List<dynamic> source, _JsonSlice slice) {
    final length = source.length;
    if (length == 0) return const <dynamic>[];
    final step = slice.step;
    var start = slice.start ?? (step > 0 ? 0 : length - 1);
    var end = slice.end ?? (step > 0 ? length : -1);
    if (slice.start != null && slice.start! < 0) start += length;
    if (slice.end != null && slice.end! < 0) end += length;

    final out = <dynamic>[];
    if (step > 0) {
      if (start < 0) start = 0;
      if (end > length) end = length;
      for (var i = start; i < end; i += step) {
        out.add(source[i]);
      }
    } else {
      if (start >= length) start = length - 1;
      if (end < -1) end = -1;
      for (var i = start; i > end; i += step) {
        if (i >= 0 && i < length) out.add(source[i]);
      }
    }
    return out;
  }

  // ---------------------------------------------------------- filter parser

  List<dynamic> _filter(List<dynamic> nodes, String expression) {
    var expr = expression.trim();
    if (expr.startsWith('(') && _matchingParen(expr, 0) == expr.length - 1) {
      expr = expr.substring(1, expr.length - 1).trim();
    }
    final out = <dynamic>[];
    for (final node in nodes) {
      final candidates = <dynamic>[];
      if (node is List) {
        candidates.addAll(node);
      } else if (node is Map) {
        candidates.addAll(node.values);
      } else {
        candidates.add(node);
      }
      for (final candidate in candidates) {
        try {
          final tokens = _FilterLexer(expr).tokenize();
          final value = _FilterParser(tokens, this, candidate).parse();
          if (_truthy(value)) out.add(candidate);
        } catch (_) {
          // Malformed predicates match nothing, like a failed JsonPath read.
        }
      }
    }
    return out;
  }

  List<dynamic> _pathFromCurrent(String path, dynamic from) {
    final engine = _JsonPathEvaluator(root: root, current: from);
    return engine.evaluate(path);
  }

  static bool _truthy(dynamic value) {
    if (value is _PathValue) return value.values.isNotEmpty;
    if (value is _RegexValue) return true;
    if (value == null) return false;
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) return value.isNotEmpty;
    if (value is Iterable) return value.isNotEmpty;
    return true;
  }
}

class _JsonSlice {
  const _JsonSlice(this.start, this.end, this.step);
  final int? start;
  final int? end;
  final int step;
}

// ---------------------------------------------------------------- filters

enum _TokenKind {
  path,
  string,
  number,
  regex,
  word,
  operator,
  leftParen,
  rightParen,
}

class _Token {
  const _Token(this.kind, this.text, [this.value]);
  final _TokenKind kind;
  final String text;
  final dynamic value;
}

class _PathValue {
  const _PathValue(this.values);
  final List<dynamic> values;
}

class _RegexValue {
  const _RegexValue(this.source, this.flags);
  final String source;
  final String flags;

  RegExp compile() => RegExp(
    source,
    caseSensitive: !flags.contains('i'),
    multiLine: flags.contains('m'),
    dotAll: flags.contains('s'),
  );
}

class _FilterLexer {
  _FilterLexer(this.source);
  final String source;
  var _at = 0;

  List<_Token> tokenize() {
    final tokens = <_Token>[];
    while (_at < source.length) {
      final ch = source[_at];
      if (ch.trim().isEmpty) {
        _at++;
        continue;
      }
      if (ch == '(') {
        tokens.add(const _Token(_TokenKind.leftParen, '('));
        _at++;
      } else if (ch == ')') {
        tokens.add(const _Token(_TokenKind.rightParen, ')'));
        _at++;
      } else if (ch == "'" || ch == '"') {
        tokens.add(_readString());
      } else if (ch == '/') {
        tokens.add(_readRegex());
      } else if (ch == '@' || ch == r'$') {
        tokens.add(_readPath());
      } else if (ch == '-' || _isDigit(ch)) {
        tokens.add(_readNumber());
      } else if (_isWordStart(ch)) {
        final start = _at;
        while (_at < source.length && _isWord(source[_at])) {
          _at++;
        }
        final word = source.substring(start, _at);
        tokens.add(
          _Token(
            word == 'in' || word == 'nin'
                ? _TokenKind.operator
                : _TokenKind.word,
            word,
            word == 'true'
                ? true
                : word == 'false'
                ? false
                : word == 'null'
                ? null
                : word,
          ),
        );
      } else {
        tokens.add(_readOperator());
      }
    }
    return tokens;
  }

  static bool _isDigit(String ch) {
    final c = ch.codeUnitAt(0);
    return c >= 48 && c <= 57;
  }

  static bool _isWordStart(String ch) => RegExp(r'[A-Za-z_]').hasMatch(ch);
  static bool _isWord(String ch) => RegExp(r'[A-Za-z0-9_]').hasMatch(ch);

  _Token _readString() {
    final quote = source[_at++];
    final buffer = StringBuffer();
    while (_at < source.length) {
      final ch = source[_at++];
      if (ch == quote) break;
      if (ch == r'\' && _at < source.length) {
        final next = source[_at++];
        switch (next) {
          case 'n':
            buffer.write('\n');
          case 'r':
            buffer.write('\r');
          case 't':
            buffer.write('\t');
          case 'b':
            buffer.write('\b');
          case 'f':
            buffer.write('\f');
          default:
            buffer.write(next);
        }
      } else {
        buffer.write(ch);
      }
    }
    return _Token(_TokenKind.string, quote, buffer.toString());
  }

  _Token _readRegex() {
    _at++;
    final buffer = StringBuffer();
    var inClass = false;
    while (_at < source.length) {
      final ch = source[_at++];
      if (ch == r'\') {
        if (_at >= source.length) break;
        final next = source[_at++];
        buffer.write(ch);
        buffer.write(next);
      } else if (ch == '[') {
        inClass = true;
        buffer.write(ch);
      } else if (ch == ']') {
        inClass = false;
        buffer.write(ch);
      } else if (ch == '/' && !inClass) {
        break;
      } else {
        buffer.write(ch);
      }
    }
    final start = _at;
    while (_at < source.length && RegExp(r'[a-z]').hasMatch(source[_at])) {
      _at++;
    }
    return _Token(
      _TokenKind.regex,
      source.substring(start, _at),
      _RegexValue(buffer.toString(), source.substring(start, _at)),
    );
  }

  _Token _readNumber() {
    final start = _at;
    if (source[_at] == '-') _at++;
    while (_at < source.length && _isDigit(source[_at])) {
      _at++;
    }
    if (_at < source.length && source[_at] == '.') {
      _at++;
      while (_at < source.length && _isDigit(source[_at])) {
        _at++;
      }
    }
    if (_at < source.length && (source[_at] == 'e' || source[_at] == 'E')) {
      _at++;
      if (_at < source.length && (source[_at] == '+' || source[_at] == '-')) {
        _at++;
      }
      while (_at < source.length && _isDigit(source[_at])) {
        _at++;
      }
    }
    final text = source.substring(start, _at);
    return _Token(
      _TokenKind.number,
      text,
      int.tryParse(text) ?? double.tryParse(text),
    );
  }

  _Token _readPath() {
    final start = _at;
    _at++;
    while (_at < source.length) {
      final ch = source[_at];
      if (ch == '[') {
        final close = _closingBracket(source, _at);
        if (close < 0) {
          _at = source.length;
          break;
        }
        _at = close + 1;
        continue;
      }
      if (ch == '(' || ch == ')' || ch == ',' || ch.trim().isEmpty) break;
      if (source.startsWith('&&', _at) ||
          source.startsWith('||', _at) ||
          source.startsWith('==', _at) ||
          source.startsWith('!=', _at) ||
          source.startsWith('<=', _at) ||
          source.startsWith('>=', _at) ||
          source.startsWith('=~', _at) ||
          ch == '<' ||
          ch == '>' ||
          ch == '=' ||
          ch == '!') {
        break;
      }
      _at++;
    }
    return _Token(_TokenKind.path, source.substring(start, _at));
  }

  _Token _readOperator() {
    for (final op in const [
      '&&',
      '||',
      '==',
      '!=',
      '<=',
      '>=',
      '=~',
      '<',
      '>',
      '!',
    ]) {
      if (source.startsWith(op, _at)) {
        _at += op.length;
        return _Token(_TokenKind.operator, op);
      }
    }
    // Unknown punctuation: consume it so a malformed filter cannot loop.
    final ch = source[_at++];
    return _Token(_TokenKind.operator, ch);
  }
}

class _FilterParser {
  _FilterParser(this.tokens, this.evaluator, this.current);
  final List<_Token> tokens;
  final _JsonPathEvaluator evaluator;
  final dynamic current;
  var _at = 0;

  dynamic parse() {
    if (tokens.isEmpty) return false;
    final value = _or();
    if (_at != tokens.length) {
      throw const FormatException('filter trailing input');
    }
    return value;
  }

  bool get _done => _at >= tokens.length;
  _Token get _peek => tokens[_at];

  dynamic _or() {
    var value = _and();
    while (!_done && _peek.kind == _TokenKind.operator && _peek.text == '||') {
      _at++;
      final right = _and();
      value =
          _JsonPathEvaluator._truthy(value) ||
          _JsonPathEvaluator._truthy(right);
    }
    return value;
  }

  dynamic _and() {
    var value = _not();
    while (!_done && _peek.kind == _TokenKind.operator && _peek.text == '&&') {
      _at++;
      final right = _not();
      value =
          _JsonPathEvaluator._truthy(value) &&
          _JsonPathEvaluator._truthy(right);
    }
    return value;
  }

  dynamic _not() {
    if (!_done && _peek.kind == _TokenKind.operator && _peek.text == '!') {
      _at++;
      return !_JsonPathEvaluator._truthy(_not());
    }
    return _comparison();
  }

  dynamic _comparison() {
    if (!_done && _peek.kind == _TokenKind.leftParen) {
      _at++;
      final value = _or();
      if (_done || _peek.kind != _TokenKind.rightParen) {
        throw const FormatException('unclosed filter group');
      }
      _at++;
      return value;
    }
    final left = _primary();
    if (_done ||
        _peek.kind != _TokenKind.operator ||
        !const [
          '==',
          '!=',
          '<',
          '<=',
          '>',
          '>=',
          '=~',
          'in',
          'nin',
        ].contains(_peek.text)) {
      return left;
    }
    final op = _peek.text;
    _at++;
    final right = _primary();
    return _compare(left, op, right);
  }

  dynamic _primary() {
    if (_done) throw const FormatException('missing operand');
    final token = _peek;
    _at++;
    switch (token.kind) {
      case _TokenKind.path:
        return _PathValue(evaluator._pathFromCurrent(token.text, current));
      case _TokenKind.string:
      case _TokenKind.number:
      case _TokenKind.word:
        return token.value;
      case _TokenKind.regex:
        return token.value;
      case _TokenKind.leftParen:
        _at--;
        return _comparison();
      default:
        throw FormatException('unexpected filter token ${token.text}');
    }
  }

  bool _compare(dynamic left, String operator, dynamic right) {
    if (left is _PathValue) {
      if (left.values.isEmpty) return false;
      return left.values.any((v) => _compare(v, operator, right));
    }
    if (right is _PathValue) {
      if (right.values.isEmpty) return false;
      return right.values.any((v) => _compare(left, operator, v));
    }
    if (operator == '=~') {
      if (right is! _RegexValue || left is! String) return false;
      try {
        return right.compile().hasMatch(left);
      } catch (_) {
        return false;
      }
    }
    if (operator == '==' || operator == '!=') {
      final equal = _jsonEquals(left, right);
      return operator == '==' ? equal : !equal;
    }
    if (operator == 'in' || operator == 'nin') {
      final contained = right is List && right.any((v) => _jsonEquals(left, v));
      return operator == 'in' ? contained : !contained;
    }
    var order = 0;
    if (left is num && right is num) {
      order = left.compareTo(right);
    } else if (left is String && right is String) {
      order = left.compareTo(right);
    } else {
      return false;
    }
    switch (operator) {
      case '<':
        return order < 0;
      case '<=':
        return order <= 0;
      case '>':
        return order > 0;
      case '>=':
        return order >= 0;
      default:
        return false;
    }
  }

  static bool _jsonEquals(dynamic left, dynamic right) {
    if (left == null || right == null) return left == right;
    if (left is num && right is num) return left == right;
    if (left is String && right is String) return left == right;
    // Jayway-style cross-type equality: sources routinely compare a
    // numeric field against a quoted literal (`@.chapter_type == '0'`
    // over `0`) or the reverse (`== 0` over `"0"`). A string that is
    // not a number never equals a number.
    if (left is num && right is String) {
      final parsed = num.tryParse(right.trim());
      return parsed != null && left == parsed;
    }
    if (left is String && right is num) {
      final parsed = num.tryParse(left.trim());
      return parsed != null && parsed == right;
    }
    if (left is bool && right is bool) return left == right;
    if (left is List && right is List) {
      if (left.length != right.length) return false;
      for (var i = 0; i < left.length; i++) {
        if (!_jsonEquals(left[i], right[i])) return false;
      }
      return true;
    }
    if (left is Map && right is Map) {
      if (left.length != right.length) return false;
      for (final key in left.keys) {
        if (!right.containsKey(key) || !_jsonEquals(left[key], right[key])) {
          return false;
        }
      }
      return true;
    }
    return false;
  }
}

int _closingBracket(String path, int open) {
  var depth = 0;
  var paren = 0;
  String? quote;
  var regex = false;
  var inClass = false;
  for (var i = open; i < path.length; i++) {
    final ch = path[i];
    if (quote != null) {
      if (ch == r'\') {
        i++;
      } else if (ch == quote) {
        quote = null;
      }
      continue;
    }
    if (regex) {
      if (ch == r'\') {
        i++;
      } else if (ch == '[') {
        inClass = true;
      } else if (ch == ']') {
        inClass = false;
      } else if (ch == '/' && !inClass) {
        regex = false;
      }
      continue;
    }
    if (ch == "'" || ch == '"') {
      quote = ch;
    } else if (ch == '/' && paren > 0) {
      regex = true;
    } else if (ch == '[') {
      depth++;
    } else if (ch == ']') {
      depth--;
      if (depth == 0) return i;
    } else if (ch == '(') {
      paren++;
    } else if (ch == ')') {
      paren--;
    }
  }
  return -1;
}

List<String> _splitTopLevel(String source, String separator) {
  final out = <String>[];
  var depth = 0;
  var paren = 0;
  var start = 0;
  String? quote;
  for (var i = 0; i < source.length; i++) {
    final ch = source[i];
    if (quote != null) {
      if (ch == r'\') {
        i++;
      } else if (ch == quote) {
        quote = null;
      }
    } else if (ch == "'" || ch == '"') {
      quote = ch;
    } else if (ch == '[') {
      depth++;
    } else if (ch == ']') {
      depth--;
    } else if (ch == '(') {
      paren++;
    } else if (ch == ')') {
      paren--;
    } else if (ch == separator && depth == 0 && paren == 0) {
      out.add(source.substring(start, i));
      start = i + 1;
    }
  }
  out.add(source.substring(start));
  return out;
}

int _matchingParen(String source, int open) {
  var depth = 0;
  String? quote;
  for (var i = open; i < source.length; i++) {
    final ch = source[i];
    if (quote != null) {
      if (ch == r'\') {
        i++;
      } else if (ch == quote) {
        quote = null;
      }
    } else if (ch == "'" || ch == '"') {
      quote = ch;
    } else if (ch == '(') {
      depth++;
    } else if (ch == ')') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}
