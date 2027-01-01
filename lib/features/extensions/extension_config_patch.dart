import 'dart:convert';

/// 把新名称/注释写回扩展源码的 config（batch213 终端编辑
/// 名称和注释）：只替换 config 对象字面量顶层 name/note
/// （兼容别名 comment）的值，缺失时在 `{` 后插入；源码里
/// 另有 `config.name = ...` 之类赋值会覆盖字面量，一并改写。
/// 其余源码原样保留。找不到 config 对象字面量时抛
/// [FormatException]，调用方不落库、提示用编辑源码改。
String patchExtensionConfigSource(
  String script, {
  required String name,
  required String note,
}) {
  final trimmedName = name.trim();
  if (trimmedName.isEmpty) {
    throw const FormatException('扩展名称不能为空');
  }
  final trimmedNote = note.trim();
  final brace = _findConfigBrace(script);
  if (brace < 0) {
    throw const FormatException('源码里找不到 config 对象，无法自动改名称/注释，请用「编辑源码」修改');
  }
  // (start, end, replacement) 替换表，最后倒序应用防偏移。
  final edits = <(int, int, String)>[];
  final props = _scanObjectProps(script, brace);
  var hasName = false;
  var hasNote = false;
  for (final prop in props) {
    switch (prop.key) {
      case 'name':
        hasName = true;
        edits.add((prop.valueStart, prop.valueEnd, jsonEncode(trimmedName)));
      case 'note':
      case 'comment':
        // note 与别名 comment 都改：fromJson 取 note ?? comment，
        // 只改一个会留旧注释在另一字段里。
        hasNote = true;
        edits.add((prop.valueStart, prop.valueEnd, jsonEncode(trimmedNote)));
    }
  }
  final inserts = <String>[
    if (!hasName) 'name: ${jsonEncode(trimmedName)}',
    if (!hasNote && trimmedNote.isNotEmpty) 'note: ${jsonEncode(trimmedNote)}',
  ];
  if (inserts.isNotEmpty) {
    edits.add((brace + 1, brace + 1, '\n  ${inserts.join(',\n  ')},'));
  }
  edits.addAll(_scanConfigAssignments(script, trimmedName, trimmedNote));
  edits.sort((a, b) => b.$1.compareTo(a.$1));
  var out = script;
  var lastStart = script.length + 1;
  for (final (start, end, replacement) in edits) {
    if (end > lastStart) continue; // 重叠替换只取最靠后一处
    out = out.replaceRange(start, end, replacement);
    lastStart = start;
  }
  return out;
}

/// 找 `config = {` 的左花括号下标（var/let/const/裸赋值，
/// 不认 `x.config = {` 与比较/箭头）。找不到返回 -1。
int _findConfigBrace(String s) {
  var i = 0;
  while (i < s.length) {
    final skipped = _skipTrivia(s, i);
    if (skipped > i) {
      i = skipped;
      continue;
    }
    if (_wordAt(s, i, 'config') &&
        (i == 0 || s[i - 1] != '.') &&
        !_isIdentChar(i > 0 ? s[i - 1] : '')) {
      var j = _skipWsComments(s, i + 6);
      if (j < s.length &&
          s[j] == '=' &&
          (j + 1 >= s.length || (s[j + 1] != '=' && s[j + 1] != '>'))) {
        j = _skipWsComments(s, j + 1);
        if (j < s.length && s[j] == '{') return j;
      }
    }
    i++;
  }
  return -1;
}

typedef _Prop = ({String key, int valueStart, int valueEnd});

/// 扫描对象字面量顶层属性（只认 `key: value`，展开/简写/
/// 方法跳过），返回各属性值在源码中的区间。
List<_Prop> _scanObjectProps(String s, int brace) {
  final props = <_Prop>[];
  var i = brace + 1;
  while (i < s.length) {
    i = _skipWsComments(s, i);
    if (i >= s.length) break;
    if (s[i] == '}') break;
    if (s[i] == ',') {
      i++;
      continue;
    }
    // 键：标识符或字符串字面量。
    String? key;
    if (_isIdentStart(s[i])) {
      final start = i;
      while (i < s.length && _isIdentChar(s[i])) {
        i++;
      }
      key = s.substring(start, i);
    } else if (s[i] == '"' || s[i] == "'") {
      final end = _skipString(s, i);
      key = _decodeStringLiteral(s.substring(i, end));
      i = end;
    }
    i = _skipWsComments(s, i);
    if (key == null || i >= s.length || s[i] != ':') {
      // 展开/简写/方法等非 key:value 项，整项跳过。
      i = _scanValueEnd(s, i, stopAtComma: true);
      continue;
    }
    i = _skipWsComments(s, i + 1);
    final valueStart = i;
    final valueEnd = _scanValueEnd(s, i, stopAtComma: true);
    // 值区间去尾空白，替换不吃掉逗号前的排版。
    var end = valueEnd;
    while (end > valueStart && ' \t\r\n'.contains(s[end - 1])) {
      end--;
    }
    props.add((key: key, valueStart: valueStart, valueEnd: end));
    i = valueEnd;
  }
  return props;
}

/// 扫描 `config.name = ...` / `config['note'] = ...` 赋值，
/// 返回其右值替换区间（这类赋值运行时覆盖字面量，必须同改）。
List<(int, int, String)> _scanConfigAssignments(
  String s,
  String name,
  String note,
) {
  final edits = <(int, int, String)>[];
  var i = 0;
  while (i < s.length) {
    final skipped = _skipTrivia(s, i);
    if (skipped > i) {
      i = skipped;
      continue;
    }
    if (_wordAt(s, i, 'config') &&
        (i == 0 || s[i - 1] != '.') &&
        !_isIdentChar(i > 0 ? s[i - 1] : '')) {
      var j = _skipWsComments(s, i + 6);
      String? key;
      if (j < s.length && s[j] == '.') {
        j = _skipWsComments(s, j + 1);
        final start = j;
        while (j < s.length && _isIdentChar(s[j])) {
          j++;
        }
        if (j > start) key = s.substring(start, j);
      } else if (j < s.length && s[j] == '[') {
        j = _skipWsComments(s, j + 1);
        if (j < s.length && (s[j] == '"' || s[j] == "'")) {
          final end = _skipString(s, j);
          key = _decodeStringLiteral(s.substring(j, end));
          j = _skipWsComments(s, end);
          if (j < s.length && s[j] == ']') {
            j++;
          } else {
            key = null;
          }
        }
      }
      if (key == 'name' || key == 'note' || key == 'comment') {
        final k = _skipWsComments(s, j);
        if (k < s.length &&
            s[k] == '=' &&
            (k + 1 >= s.length || (s[k + 1] != '=' && s[k + 1] != '>'))) {
          final valueStart = _skipWsComments(s, k + 1);
          final valueEnd = _scanValueEnd(s, valueStart, stopAtComma: false);
          var end = valueEnd;
          while (end > valueStart && ' \t\r'.contains(s[end - 1])) {
            end--;
          }
          edits.add((valueStart, end, jsonEncode(key == 'name' ? name : note)));
          i = valueEnd;
          continue;
        }
      }
    }
    i++;
  }
  return edits;
}

/// 从 [start] 扫描一个 JS 表达式的结束位置：同层逗号
/// （[stopAtComma] 时）/分号/换行/未闭合的右括号处停。
/// 字符串、模板串、注释、正则字面量整体跳过不误判括号。
int _scanValueEnd(String s, int start, {required bool stopAtComma}) {
  var i = start;
  var depth = 0;
  var prevSignificant = '';
  while (i < s.length) {
    final c = s[i];
    if (depth == 0) {
      if (c == ';') return i;
      // 对象属性值可跨行（逗号/右花括号定界）；赋值右值靠
      // 换行定界（ASI），但运算符后换行是续行不算结束。
      if (c == '\n' &&
          !stopAtComma &&
          !'+-*/%&|^?:.<>=!'.contains(prevSignificant)) {
        return i;
      }
      if (stopAtComma && c == ',') return i;
      if (c == '}' || c == ']' || c == ')') return i;
    }
    final skipped = _skipTrivia(s, i, prevSignificant: prevSignificant);
    if (skipped > i) {
      // 字符串/正则等是值本身，之后跟的 / 是除号不是正则。
      prevSignificant = 'x';
      i = skipped;
      continue;
    }
    if (c == '(' || c == '[' || c == '{') depth++;
    if (c == ')' || c == ']' || c == '}') depth--;
    if (!' \t\r'.contains(c)) prevSignificant = c;
    i++;
  }
  return i;
}

/// 跳过当前位置的字符串/模板串/注释/正则字面量，
/// 不是这些时返回 [i] 本身。正则只在前一有效字符表明
/// 此处应是表达式开头时识别（避免把除号当正则）。
int _skipTrivia(String s, int i, {String prevSignificant = ''}) {
  if (i >= s.length) return i;
  final c = s[i];
  if (c == '"' || c == "'") return _skipString(s, i);
  if (c == '`') return _skipTemplate(s, i);
  if (c == '/' && i + 1 < s.length) {
    if (s[i + 1] == '/') {
      final nl = s.indexOf('\n', i);
      return nl < 0 ? s.length : nl;
    }
    if (s[i + 1] == '*') {
      final end = s.indexOf('*/', i + 2);
      return end < 0 ? s.length : end + 2;
    }
    if (prevSignificant.isEmpty ||
        '=(,:[!&|?{};+-*%<>^~'.contains(prevSignificant)) {
      return _skipRegex(s, i);
    }
  }
  return i;
}

int _skipString(String s, int i) {
  final quote = s[i];
  i++;
  while (i < s.length) {
    if (s[i] == r'\') {
      i += 2;
    } else if (s[i] == quote) {
      return i + 1;
    } else if (s[i] == '\n') {
      return i; // 未闭合字符串，按行尾止损
    } else {
      i++;
    }
  }
  return i;
}

int _skipTemplate(String s, int i) {
  i++;
  while (i < s.length) {
    if (s[i] == r'\') {
      i += 2;
    } else if (s[i] == '`') {
      return i + 1;
    } else if (s[i] == r'$' && i + 1 < s.length && s[i + 1] == '{') {
      // ${} 内是表达式，括号配平扫描（内部字符串同样跳过）。
      var depth = 1;
      i += 2;
      while (i < s.length && depth > 0) {
        final skipped = _skipTrivia(s, i);
        if (skipped > i) {
          i = skipped;
          continue;
        }
        if (s[i] == '{') depth++;
        if (s[i] == '}') depth--;
        i++;
      }
    } else {
      i++;
    }
  }
  return i;
}

int _skipRegex(String s, int i) {
  i++;
  var inClass = false;
  while (i < s.length) {
    final c = s[i];
    if (c == r'\') {
      i += 2;
      continue;
    }
    if (c == '\n') return i;
    if (c == '[') inClass = true;
    if (c == ']') inClass = false;
    if (c == '/' && !inClass) {
      i++;
      while (i < s.length && _isIdentChar(s[i])) {
        i++; // flags
      }
      return i;
    }
    i++;
  }
  return i;
}

int _skipWsComments(String s, int i) {
  while (i < s.length) {
    if (' \t\r\n'.contains(s[i])) {
      i++;
    } else if (s.startsWith('//', i)) {
      final nl = s.indexOf('\n', i);
      i = nl < 0 ? s.length : nl;
    } else if (s.startsWith('/*', i)) {
      final end = s.indexOf('*/', i + 2);
      i = end < 0 ? s.length : end + 2;
    } else {
      break;
    }
  }
  return i;
}

bool _wordAt(String s, int i, String word) =>
    s.startsWith(word, i) &&
    (i + word.length >= s.length || !_isIdentChar(s[i + word.length]));

bool _isIdentStart(String c) =>
    c.isNotEmpty &&
    (RegExp(r'[A-Za-z_$]').hasMatch(c) || c.codeUnitAt(0) > 127);

bool _isIdentChar(String c) =>
    c.isNotEmpty &&
    (RegExp(r'[A-Za-z0-9_$]').hasMatch(c) || c.codeUnitAt(0) > 127);

/// 解码简单字符串字面量（键名用，只处理常见转义）。
String? _decodeStringLiteral(String literal) {
  if (literal.length < 2) return null;
  final body = literal.substring(1, literal.length - 1);
  return body.replaceAllMapped(RegExp(r'\\(.)'), (m) => m.group(1)!);
}
