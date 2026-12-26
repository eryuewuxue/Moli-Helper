import 'dart:convert';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import 'rule_json_path.dart';

/// Original implementation of the Legado *rule protocol* for HTML pages:
/// Default (Jsoup-style) rules, `@css:`, `@xpath:` (subset), pure-regex
/// `:` rules and the `&&` / `||` / `%%` connectors.
///
/// Only the documented rule syntax/behaviour is followed; no code is
/// taken from any Legado client.

/// One element matched by a selector rule. Book/chapter list items are
/// handed to field rules as [RuleElement]s so relative rules resolve
/// inside the item, exactly like a JSON item map does for JSONPath.
class RuleElement {
  RuleElement(this.element);

  final dom.Element element;

  String get text => LegadoRuleParser.elementText(element);
  String get html => element.innerHtml;
  String get outerHtml => element.outerHtml;

  @override
  String toString() => outerHtml;
}

/// The four selector/text modes of a Legado `SourceRule`.
///
/// `jsoup` also covers explicit `@css:` rules (which are Jsoup CSS), and
/// `jsonPath` is selected automatically when the current content is JSON.
enum LegadoRuleMode { jsoup, xpath, jsonPath, regex }

class LegadoRuleParser {
  LegadoRuleParser._();

  static const _valueKeywords = <String>{
    'text',
    'owntext',
    'textnodes',
    'html',
    'all',
    'href',
    'src',
  };

  /// Whether [rule] (already stripped of JS/template/`##` parts) is a
  /// selector/regex rule rather than a literal or JSONPath.
  static bool isSelectorRule(String rule) {
    final r = rule.trim();
    if (r.isEmpty) return false;
    final lower = r.toLowerCase();
    if (lower.startsWith('@css:') ||
        lower.startsWith('@xpath:') ||
        r.startsWith('//') ||
        r.startsWith('.//') ||
        r.startsWith('(/')) {
      return true;
    }
    if (r.startsWith(':')) return true; // pure regex rule
    if (r.startsWith('.') || r.startsWith('#')) return true; // CSS shorthand
    final first = r.split('@').first.trim().toLowerCase();
    if (first.startsWith('class.') ||
        first.startsWith('id.') ||
        first.startsWith('tag.') ||
        first.startsWith('text.') ||
        first == 'children' ||
        first.startsWith('children.') ||
        first.startsWith('children[')) {
      return true;
    }
    // Bare value (`href`, `text`, ...) applied to the current element.
    if (_valueKeywords.contains(lower)) return true;
    // Bare selector with an explicit value tail: `a@text`, `div.book@html`,
    // `div.wrap > a@href`, `ul li@href`.  The broadened CSS case is kept
    // behind the presence of `@` because `isSelectorRule` is also used to
    // distinguish `{{JS expression}}` from a rule.
    if (r.contains('@')) {
      if (RegExp(r'^[A-Za-z][\w-]*([.#][\w-]+)*(\[[^\]]*\])?$')
          .hasMatch(first)) {
        return true;
      }
      if (_looksLikeDefaultCss(first)) return true;
    }
    return false;
  }

  /// Classifies a selector fragment using legado-E's precedence.
  ///
  /// `@css:` is Jsoup/CSS, `/` (including `/html/...` and `//...`) is XPath,
  /// and JSONPath is selected automatically when the current content is JSON.
  /// This is the API the engine should call before choosing a rule handler.
  static LegadoRuleMode detectRuleMode(String rawRule, {dynamic content}) {
    final r = rawRule.trim();
    if (r.isEmpty) return LegadoRuleMode.jsoup;
    final lower = r.toLowerCase();
    if (lower.startsWith('@css:')) return LegadoRuleMode.jsoup;
    if (lower.startsWith('@xpath:') ||
        r.startsWith('/') ||
        r.startsWith('(//') ||
        r.startsWith('(/')) {
      return LegadoRuleMode.xpath;
    }
    if (lower.startsWith('@json:') ||
        r.startsWith(r'$.') ||
        r.startsWith(r'$[') ||
        r == r'$' ||
        (isJsonContent(content) && !r.startsWith(':'))) {
      return LegadoRuleMode.jsonPath;
    }
    if (r.startsWith(':')) return LegadoRuleMode.regex;
    return LegadoRuleMode.jsoup;
  }

  static bool _looksLikeDefaultCss(String selector) {
    final s = selector.trim();
    if (s.isEmpty || !RegExp(r'^[A-Za-z.#*\[]').hasMatch(s)) return false;
    return RegExp(r'''^[A-Za-z0-9_.#*:()\[\]=~^$|"'@!,+>\- \t\r\n]+$''')
        .hasMatch(s);
  }

  /// True for a decoded JSON object/array or a string containing JSON.
  static bool isJsonContent(dynamic content) {
    if (content is Map || content is List) return true;
    if (content is! String) return false;
    final t = content.trim();
    if (!(t.startsWith('{') || t.startsWith('['))) return false;
    try {
      final decoded = jsonDecode(t);
      return decoded is Map || decoded is List;
    } catch (_) {
      return false;
    }
  }

  /// Splits [rule] on a top-level connector (`&&`, `||`, `%%`).
  /// Connectors inside `{{...}}`, quotes, `[...]` or a `<js>...</js>`
  /// script are not split, and an `@js:` script consumes the rest of
  /// the rule. Without the script guards a chapterList such as
  /// `<js>var titles=d.titles||[];...</js>$[*]` was cut at the `||`
  /// inside the script and silently produced an empty TOC.
  /// Returns null when there is no top-level connector.
  static (String, List<String>)? splitConnectors(String rule) {
    final (op, parts) = _earliestConnector(rule);
    return op == null ? null : (op, parts);
  }

  /// RuleAnalyzer.splitRule("&&", "||", "%%"): split at the first top-level
  /// connector regardless of its kind, then classify each remaining part.
  /// This matters for mixed rules such as `a||b&&c` (the reference outer
  /// operator is `||`, not `&&`).
  static (String?, List<String>) _earliestConnector(String rule) {
    var depth = 0;
    var braceDepth = 0;
    String? quote;
    var start = 0;
    var i = 0;
    while (i < rule.length) {
      final ch = rule[i];
      if (quote != null) {
        if (ch == quote && (i == 0 || rule[i - 1] != r'\')) quote = null;
        i++;
        continue;
      }
      if (ch == "'" || ch == '"') {
        quote = ch;
      } else if (ch == '[' || ch == '(') {
        depth++;
      } else if (ch == ']' || ch == ')') {
        if (depth > 0) depth--;
      } else if (rule.startsWith('{{', i)) {
        braceDepth++;
        i += 2;
        continue;
      } else if (rule.startsWith('}}', i)) {
        if (braceDepth > 0) braceDepth--;
        i += 2;
        continue;
      } else if (depth == 0 && braceDepth == 0) {
        // A `<js>...</js>` script is opaque: connectors inside it are
        // JavaScript operators, not rule connectors. Skip the whole
        // span so a connector after `</js>` still splits. An unclosed
        // script (or an `@js:` script, which runs to the end of the
        // rule) leaves nothing splittable after it.
        if (rule.startsWith('<js>', i)) {
          final end = rule.indexOf('</js>', i + 4);
          if (end < 0) break;
          i = end + 5;
          continue;
        }
        if (rule.startsWith('@js:', i)) break;
        for (final op in const ['&&', '||', '%%']) {
          if (!rule.startsWith(op, i)) continue;
          final out = <String>[rule.substring(start, i).trim()];
          final rest = splitConnectors(rule.substring(i + op.length));
          if (rest == null) {
            out.add(rule.substring(i + op.length).trim());
          } else {
            out.addAll(rest.$2);
          }
          return (op, out.where((part) => part.isNotEmpty).toList());
        }
      }
      i++;
    }
    return (null, <String>[rule]);
  }

  /// Whether a connector part produced no value.  Blank String items inside
  /// a non-empty List are real values; only an empty top-level result is
  /// skipped by `||`.
  static bool connectorValueIsEmpty(dynamic value) {
    if (value == null) return true;
    if (value is String) return value.isEmpty;
    if (value is List) return value.isEmpty;
    return false;
  }

  /// Folds evaluated connector parts like AnalyzeByJSoup.
  ///
  /// The engine should evaluate `||` lazily and pass the results here.  `&&`
  /// concatenates all non-empty lists preserving order; `%%` interleaves by
  /// the first list's length (then newline-joins in getString).  This replaces
  /// the old directly-joined `&&` and uses `\n` for text results.
  static dynamic combineConnectors(String operator, List<dynamic> values) {
    if (operator == '||') {
      for (final value in values) {
        if (!connectorValueIsEmpty(value)) return value;
      }
      return null;
    }
    final lists = <List<dynamic>>[];
    for (final value in values) {
      if (connectorValueIsEmpty(value)) continue;
      lists.add(value is List ? List<dynamic>.of(value) : <dynamic>[value]);
    }
    if (lists.isEmpty) return <dynamic>[];
    if (operator == '%%') {
      final out = <dynamic>[];
      for (var i = 0; i < lists.first.length; i++) {
        for (final list in lists) {
          if (i < list.length) out.add(list[i]);
        }
      }
      return out;
    }
    return <dynamic>[for (final list in lists) ...list];
  }

  /// Jayway-style JSONPath evaluator re-exported for engine wiring.
  static List<dynamic> jsonPathAll(
    dynamic root,
    String path, {
    dynamic current,
  }) {
    return LegadoJsonPath.query(root, path, current: current);
  }

  /// JSONPath scalar form: a top-level result list is newline-joined.
  static String jsonPathString(dynamic root, String path, {dynamic current}) {
    return LegadoJsonPath.queryString(root, path, current: current);
  }

  /// Evaluates a selector/regex rule against [content] (HTML string,
  /// [RuleElement], [dom.Element]/[dom.Document], or a plain string for
  /// regex rules). Always returns every match: [RuleElement]s for
  /// selector-only rules, strings for value/regex rules.
  static List<dynamic> evaluateAll(String rule, dynamic content) {
    final r = rule.trim();
    if (r.isEmpty) return const <dynamic>[];
    final lower = r.toLowerCase();
    if (r.startsWith(':')) return _regexRule(r.substring(1), content);
    if (lower.startsWith('@css:')) {
      return _cssRule(r.substring(5).trim(), content);
    }
    if (lower.startsWith('@xpath:')) {
      return _xpathRule(r.substring(7).trim(), content);
    }
    if (r.startsWith('/') || r.startsWith('(//') || r.startsWith('(/')) {
      // Legado: any rule starting with `/` is XPath (`/html/...`, `//...`).
      return _xpathRule(r, content);
    }
    return _defaultRule(r, content);
  }

  // ------------------------------------------------------------ content

  static dom.Element? _rootElement(dynamic content) {
    if (content is RuleElement) return content.element;
    if (content is dom.Element) return content;
    if (content is dom.Document) return content.documentElement;
    if (content is String) {
      final t = content.trim();
      if (t.isEmpty) return null;
      final doc = html_parser.parse(content);
      return doc.documentElement;
    }
    return null;
  }

  static String _contentString(dynamic content) {
    if (content is RuleElement) return content.outerHtml;
    if (content is dom.Element) return content.outerHtml;
    if (content is dom.Document) return content.outerHtml;
    return content?.toString() ?? '';
  }

  // ------------------------------------------------------------- regex

  /// Implements legado's pure-regex mode (`:pattern`, optionally chained
  /// with `&&`).  Every returned item is `[fullMatch, group1, group2, ...]`
  /// so that a following `$1`/`$2` value can select a capture.  For multiple
  /// stages the earlier stages contribute their full matches to the text on
  /// which the final stage runs (AnalyzeByRegex.getElement/getElements).
  static List<List<String>> regexMatches(String rule, dynamic content) {
    var r = rule.trim();
    if (r.startsWith(':')) r = r.substring(1);
    if (r.isEmpty) return const <List<String>>[];
    final stages = r
        .split('&&')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (stages.isEmpty) return const <List<String>>[];
    var text = _contentString(content);
    try {
      for (var stage = 0; stage < stages.length; stage++) {
        // Match the selector/regex engine's flags. Legado source rules
        // routinely use a non-greedy `.*?` field across newline-separated
        // HTML, so a plain RegExp here silently loses every item.
        final re = RegExp(stages[stage], dotAll: true, multiLine: true);
        final matches = re.allMatches(text).toList();
        if (matches.isEmpty) return const <List<String>>[];
        if (stage < stages.length - 1) {
          final buf = StringBuffer();
          for (final match in matches) {
            buf.write(match.group(0) ?? '');
          }
          text = buf.toString();
          continue;
        }
        return [
          for (final match in matches)
            <String>[
              match.group(0) ?? '',
              for (var g = 1; g <= match.groupCount; g++) match.group(g) ?? '',
            ],
        ];
      }
    } catch (_) {
      return const <List<String>>[];
    }
    return const <List<String>>[];
  }

  /// `$0` is the full match and `$1..$n` are captures from [match].
  static String expandRegexReplacement(Match match, String replacement) {
    final buf = StringBuffer();
    for (var i = 0; i < replacement.length; i++) {
      final ch = replacement[i];
      if (ch == r'\' && i + 1 < replacement.length) {
        buf.write(replacement[++i]);
        continue;
      }
      if (ch == r'$' && i + 1 < replacement.length) {
        final next = replacement[i + 1];
        if (next == r'$') {
          buf.write(r'$');
          i++;
          continue;
        }
        final digit = next.codeUnitAt(0) - 48;
        if (digit >= 0 && digit <= 9) {
          var number = digit;
          i++;
          // Kotlin prefers the longest group number that still fits.
          while (i + 1 < replacement.length) {
            final d = replacement.codeUnitAt(i + 1) - 48;
            if (d < 0 || d > 9) break;
            final candidate = number * 10 + d;
            if (candidate > match.groupCount) break;
            number = candidate;
            i++;
          }
          buf.write(
            number == 0 ? match.group(0) ?? '' : match.group(number) ?? '',
          );
          continue;
        }
      }
      buf.write(ch);
    }
    return buf.toString();
  }

  /// Implements AnalyzeRule's `##regex##replacement[###]` replacement.
  ///
  /// The trailing `###` form returns only the first matched replacement.
  /// `$0..$n` in the replacement are expanded (Dart's replaceAll would write
  /// them literally).  An invalid regex retains Kotlin's literal fallback.
  static String applyReplacement(String input, String rule) {
    if (!rule.startsWith('##')) return input;
    final parts = rule.split('##');
    if (parts.length < 3) return input;
    final pattern = parts[1];
    if (pattern.isEmpty) return input;
    final replacement = parts[2];
    final firstOnly = parts.length > 3;
    final RegExp re;
    try {
      re = RegExp(pattern);
    } catch (_) {
      return firstOnly ? replacement : input.replaceAll(pattern, replacement);
    }
    if (firstOnly) {
      final match = re.firstMatch(input);
      if (match == null) return '';
      return expandRegexReplacement(match, replacement);
    }
    return input.replaceAllMapped(
      re,
      (match) => expandRegexReplacement(match, replacement),
    );
  }

  /// Legacy result shape kept for `evaluateAll` compatibility.  New callers
  /// should use [regexMatches] (it retains `$0` and capture indices).
  static List<dynamic> _regexRule(String pattern, dynamic content) {
    if (pattern.isEmpty) return const <dynamic>[];
    final text = _contentString(content);
    final RegExp re;
    try {
      re = RegExp(pattern, dotAll: true, multiLine: true);
    } catch (_) {
      return const <dynamic>[];
    }
    final out = <dynamic>[];
    for (final m in re.allMatches(text)) {
      if (m.groupCount == 0) {
        out.add(m.group(0) ?? '');
      } else {
        final buf = StringBuffer();
        for (var g = 1; g <= m.groupCount; g++) {
          buf.write(m.group(g) ?? '');
        }
        out.add(buf.toString());
      }
    }
    return out;
  }

  // ------------------------------------------------------- value taking

  static bool _isValueSegment(String segment) {
    final s = segment.trim();
    if (s.isEmpty || s.contains(' ') || s.contains('.') || s.contains('[')) {
      // Attribute names may contain '-' but not '.'/'['/space.
      return false;
    }
    return RegExp(r'^[A-Za-z][\w-]*$').hasMatch(s);
  }

  /// Rule-protocol value extraction, kept separate from element text getters.
  ///
  /// `@html` is Jsoup's outerHtml after removing script/style descendants;
  /// `@all` is the combined outerHtml of all selected elements. Attributes
  /// skip blank values and duplicates in document order. Text-like values
  /// skip empty strings. A following evalString joins multiple items by `\n`.
  static List<dynamic> _takeValues(List<dom.Element> elements, String value) {
    final lower = value.toLowerCase();
    final out = <dynamic>[];
    switch (lower) {
      case 'text':
        for (final el in elements) {
          final text = elementText(el);
          if (text.isNotEmpty) out.add(text);
        }
      case 'owntext':
        for (final el in elements) {
          final text = ownText(el);
          if (text.isNotEmpty) out.add(text);
        }
      case 'textnodes':
        for (final el in elements) {
          for (final node in el.nodes.whereType<dom.Text>()) {
            final text = _trimAsciiControl(node.text);
            if (text.isNotEmpty) out.add(text);
          }
        }
      case 'html':
        final buf = StringBuffer();
        for (final el in elements) {
          buf.write(_outerHtmlWithoutScripts(el));
        }
        final html = buf.toString();
        if (html.isNotEmpty) out.add(html);
      case 'all':
        final all = elements.map((el) => el.outerHtml).join();
        if (all.isNotEmpty) out.add(all);
      default:
        final key = value.toLowerCase();
        final seen = <String>{};
        for (final el in elements) {
          final attr = el.attributes[key] ?? el.attributes[value] ?? '';
          if (attr.trim().isEmpty) continue;
          if (seen.add(attr)) out.add(attr);
        }
    }
    return out;
  }

  static String _collapse(String s) =>
      s.replaceAll(RegExp(r'[\s\u00a0]+'), ' ').trim();

  static String _trimAsciiControl(String s) =>
      s.replaceAll(RegExp(r'^[\x00-\x20]+|[\x00-\x20]+$'), '');

  /// Jsoup `Element.ownText()`: only direct text nodes, whitespace-normalised.
  static String ownText(dom.Element el) {
    final buf = StringBuffer();
    for (final node in el.nodes.whereType<dom.Text>()) {
      buf.write(node.text);
    }
    return _collapse(buf.toString());
  }

  static String _outerHtmlWithoutScripts(dom.Element el) {
    final dom.Element clone = el.clone(true);
    for (final removed in clone.querySelectorAll('script, style').toList()) {
      removed.remove();
    }
    return clone.outerHtml;
  }

  /// Jsoup `Element.text()` shape: collapse all whitespace to single spaces;
  /// a block boundary or `<br>` inserts one separating space (not a newline)
  /// between adjacent non-whitespace text nodes. Script/style data is absent.
  static String elementText(dom.Element el) {
    final buf = StringBuffer();
    bool endsWithWhitespace() {
      if (buf.isEmpty) return true;
      final text = buf.toString();
      return _isHtmlWhitespace(text[text.length - 1]);
    }

    void walk(dom.Node node) {
      if (node is dom.Text) {
        buf.write(node.text);
        return;
      }
      if (node is dom.Element) {
        final tag = (node.localName ?? '').toLowerCase();
        if (tag == 'script' || tag == 'style') return;
        if ((_blockTags.contains(tag) || tag == 'br') &&
            !endsWithWhitespace()) {
          buf.write(' ');
        }
        if (tag == 'br') return;
        for (final child in node.nodes) {
          walk(child);
        }
      }
    }

    walk(el);
    return _collapse(buf.toString());
  }

  static bool _isHtmlWhitespace(String ch) {
    final code = ch.codeUnitAt(0);
    return code == 0x20 ||
        code == 0x09 ||
        code == 0x0a ||
        code == 0x0d ||
        code == 0x0c ||
        code == 0x0b ||
        code == 0xa0 ||
        code == 0x1680 ||
        (code >= 0x2000 && code <= 0x200a) ||
        code == 0x2028 ||
        code == 0x2029 ||
        code == 0x202f ||
        code == 0x205f ||
        code == 0x3000 ||
        code == 0xfeff;
  }

  static const _blockTags = <String>{
    'p',
    'div',
    'section',
    'article',
    'header',
    'footer',
    'li',
    'ul',
    'ol',
    'tr',
    'table',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'blockquote',
    'pre',
    'figure',
    'figcaption',
    'main',
    'nav',
    'aside',
    'dl',
    'dt',
    'dd',
  };

  // ------------------------------------------------------------ indexes

  /// Applies a Legado index spec: `0`, `-1`, `0:3`, `1:`, `:2`, `!0`,
  /// `0,2,-1`. Returns [items] unchanged for an empty/invalid spec.
  static List<dom.Element> _applyIndex(List<dom.Element> items, String? spec) {
    if (spec == null) return items;
    final parsed = _parseIndexSpec(spec);
    if (parsed == null) return items;
    final length = items.length;
    if (length == 0) return const <dom.Element>[];
    final indexes = <int>{};
    for (final item in parsed.items) {
      if (item is int) {
        final i = item < 0 ? length + item : item;
        if (i >= 0 && i < length) indexes.add(i);
        continue;
      }
      final slice = item as _LegadoIndexSlice;
      var start = slice.start ?? 0;
      var end = slice.end ?? length - 1;
      if (start < 0) start += length;
      if (end < 0) end += length;
      final stepX = slice.step;
      // Port of AnalyzeByJSoup.findIndexSet: ranges are closed, both ends
      // included, and out-of-range ends collapse to the nearest valid item.
      if ((start < 0 && end < 0) || (start >= length && end >= length)) {
        continue;
      }
      if (start >= length) {
        start = length - 1;
      } else if (start < 0) {
        start = 0;
      }
      if (end >= length) {
        end = length - 1;
      } else if (end < 0) {
        end = 0;
      }
      if (start == end || stepX >= length) {
        indexes.add(start);
        continue;
      }
      final step = stepX > 0 ? stepX : (-stepX < length ? stepX + length : 1);
      if (step <= 0) {
        indexes.add(start);
      } else if (end > start) {
        for (var i = start; i <= end; i += step) {
          indexes.add(i);
        }
      } else {
        for (var i = start; i >= end; i -= step) {
          indexes.add(i);
        }
      }
    }
    if (parsed.exclude) {
      return [
        for (var i = 0; i < length; i++)
          if (!indexes.contains(i)) items[i],
      ];
    }
    return [for (final i in indexes) items[i]];
  }

  static _LegadoIndexSpec? _parseIndexSpec(String spec) {
    var s = spec.trim();
    var exclude = false;
    if (s.startsWith('!')) {
      exclude = true;
      s = s.substring(1).trim();
    }
    if (s.isEmpty) return null;
    final items = <Object>[];
    for (final rawPart in s.split(',')) {
      final part = rawPart.trim();
      if (part.isEmpty) return null;
      if (part.contains(':')) {
        final bits = part.split(':');
        if (bits.length < 2 || bits.length > 3) return null;
        int? number(String value) {
          final t = value.trim();
          return t.isEmpty ? null : int.tryParse(t);
        }

        if (bits[0].trim().isNotEmpty && number(bits[0]) == null) return null;
        if (bits[1].trim().isNotEmpty && number(bits[1]) == null) return null;
        if (bits.length == 3 &&
            bits[2].trim().isNotEmpty &&
            number(bits[2]) == null) {
          return null;
        }
        items.add(
          _LegadoIndexSlice(
            number(bits[0]),
            number(bits[1]),
            bits.length == 3 ? number(bits[2]) ?? 1 : 1,
          ),
        );
      } else {
        final i = int.tryParse(part);
        if (i == null) return null;
        items.add(i);
      }
    }
    return items.isEmpty ? null : _LegadoIndexSpec(exclude, items);
  }

  /// Splits the dot/`!` legacy index off a selector body.  Examples:
  /// `div.-1:10:2`, `div!0:3`, `div.0,2`, `children.-1`.
  static (String, String?) _splitLegacyIndex(String body) {
    final m = RegExp(r'([.!])(!?-?\d[\d\s,:\-]*)$').firstMatch(body);
    if (m == null) return (body, null);
    final spec = m.group(2)!;
    if (_parseIndexSpec(spec) == null) return (body, null);
    final prefix = body.substring(0, m.start);
    if (prefix.isEmpty) return (body, null);
    return (prefix, m.group(1) == '!' ? '!$spec' : spec);
  }

  /// Splits a trailing `[index]` off a selector segment.
  static (String, String?) _splitBracketIndex(String segment) {
    final s = segment.trim();
    if (!s.endsWith(']')) return (s, null);
    final open = s.lastIndexOf('[');
    if (open < 0) return (s, null);
    final inside = s.substring(open + 1, s.length - 1).trim();
    if (_parseIndexSpec(inside) == null || open == 0) return (s, null);
    return (s.substring(0, open).trim(), inside);
  }

  // ------------------------------------------------------- Default rule

  static List<dynamic> _defaultRule(String rule, dynamic content) {
    final root = _rootElement(content);
    if (root == null) return const <dynamic>[];
    final segments = rule.split('@').map((s) => s.trim()).toList();
    String? value;
    if (segments.length > 1 && _isValueSegment(segments.last)) {
      value = segments.removeLast();
    } else if (segments.length == 1 &&
        _valueKeywords.contains(segments.single.toLowerCase())) {
      value = segments.single;
      segments.clear();
    }
    var current = <dom.Element>[root];
    for (final segment in segments) {
      if (segment.isEmpty) continue;
      final next = <dom.Element>[];
      for (final ctx in current) {
        next.addAll(_defaultSelect(ctx, segment));
      }
      current = _dedupe(next);
      if (current.isEmpty) break;
    }
    if (value == null) {
      return current.map(RuleElement.new).toList();
    }
    return _takeValues(current, value);
  }

  static List<dom.Element> _dedupe(List<dom.Element> items) {
    final seen = <dom.Element>{};
    return items.where(seen.add).toList();
  }

  static List<dom.Element> _descendants(dom.Element root) {
    final out = <dom.Element>[];
    void walk(dom.Element el) {
      for (final child in el.children) {
        out.add(child);
        walk(child);
      }
    }

    walk(root);
    return out;
  }

  /// One Default selector segment against one context element.
  static List<dom.Element> _defaultSelect(dom.Element ctx, String segment) {
    var (body, index) = _splitBracketIndex(segment);
    if (index == null) {
      final (withoutLegacy, legacyIndex) = _splitLegacyIndex(body);
      if (legacyIndex != null) {
        body = withoutLegacy;
        index = legacyIndex;
      }
    }
    final lower = body.toLowerCase();
    List<dom.Element> found;
    if (lower == 'children') {
      found = List.of(ctx.children);
    } else if (lower.startsWith('class.')) {
      final rest = body.substring(6).trim();
      final names = rest.split(RegExp(r'\s+')).where((n) => n.isNotEmpty);
      found = _descendants(ctx)
          .where((el) => names.every(el.classes.contains))
          .toList();
    } else if (lower.startsWith('id.')) {
      final rest = body.substring(3).trim();
      found = _descendants(ctx).where((el) => el.id == rest).toList();
      if (ctx.id == rest) found = [ctx, ...found];
    } else if (lower.startsWith('tag.')) {
      final rest = body.substring(4).trim();
      final tag = rest.toLowerCase();
      found = _descendants(ctx)
          .where((el) => tag == '*' || el.localName == tag)
          .toList();
    } else if (lower.startsWith('text.')) {
      var keyword = body.substring(5).trim();
      // Deepest elements whose own text contains the keyword.
      found = _descendants(ctx).where((el) {
        final own = el.nodes.whereType<dom.Text>().map((t) => t.text).join();
        return own.contains(keyword);
      }).toList();
    } else {
      // Bare tag / CSS-ish segment (`a`, `div.book`, `.book`, `#main`).
      found = _cssSelect(ctx, body);
    }
    return _applyIndex(found, index);
  }

  // ------------------------------------------------------------ CSS rule

  static List<dynamic> _cssRule(String rule, dynamic content) {
    final root = _rootElement(content);
    if (root == null) return const <dynamic>[];
    var selector = rule;
    String? value;
    // Split a trailing @value (outside []/quotes).
    var depth = 0;
    String? quote;
    var at = -1;
    for (var i = 0; i < rule.length; i++) {
      final ch = rule[i];
      if (quote != null) {
        if (ch == quote) quote = null;
      } else if (ch == "'" || ch == '"') {
        quote = ch;
      } else if (ch == '[' || ch == '(') {
        depth++;
      } else if (ch == ']' || ch == ')') {
        if (depth > 0) depth--;
      } else if (ch == '@' && depth == 0) {
        at = i;
      }
    }
    if (at > 0) {
      final tail = rule.substring(at + 1).trim();
      if (_isValueSegment(tail)) {
        value = tail;
        selector = rule.substring(0, at).trim();
      }
    }
    final elements = _cssSelect(root, selector);
    if (value == null) return elements.map(RuleElement.new).toList();
    return _takeValues(elements, value);
  }

  /// CSS selection with the Jsoup pseudo-classes book sources use
  /// (`:eq`, `:lt`, `:gt`, `:first`, `:last`, `:contains`,
  /// `:containsOwn`, `:has`) layered over package:html's selector
  /// engine. Unsupported selectors yield no matches instead of throwing.
  static List<dom.Element> _cssSelect(dom.Element root, String selector) {
    final sel = selector.trim();
    if (sel.isEmpty) return const <dom.Element>[];
    if (!RegExp(
      r':(eq|lt|gt|first|last|containsOwn|contains|has|matchesOwn|matches)\b',
    ).hasMatch(sel)) {
      return _cssSelectPlain(root, sel);
    }
    // Pseudo-classes bind to their own compound segment, so evaluate
    // segment by segment across combinators.
    var current = <dom.Element>[root];
    for (final (combinator, segment) in _cssSegments(sel)) {
      final (plain, filters) = _stripPseudos(segment);
      final next = <dom.Element>[];
      for (final ctx in current) {
        List<dom.Element> pool;
        switch (combinator) {
          case '>':
            pool = plain.isEmpty
                ? List.of(ctx.children)
                : _cssSelectPlain(
                    ctx,
                    plain,
                  ).where((el) => el.parent == ctx).toList();
          case '+':
          case '~':
            final parent = ctx.parent;
            if (parent == null) {
              pool = const [];
            } else {
              final siblings = parent.children;
              final at = siblings.indexOf(ctx);
              final after = combinator == '+'
                  ? siblings.skip(at + 1).take(1)
                  : siblings.skip(at + 1);
              pool = plain.isEmpty
                  ? after.toList()
                  : _cssSelectPlain(
                      parent,
                      plain,
                    ).where(after.contains).toList();
            }
          default: // descendant
            pool = plain.isEmpty
                ? _descendants(ctx)
                : _cssSelectPlain(ctx, plain);
        }
        var matched = pool;
        for (final f in filters) {
          matched = f(matched);
        }
        next.addAll(matched);
      }
      current = _dedupe(next);
      if (current.isEmpty) break;
    }
    return current;
  }

  static List<dom.Element> _cssSelectPlain(dom.Element root, String selector) {
    final sel = selector.trim();
    if (sel.isEmpty || sel == '*') return _descendants(root);
    List<dom.Element> result;
    try {
      result = root.querySelectorAll(sel);
    } catch (_) {
      return const <dom.Element>[];
    }
    // querySelectorAll excludes the context element itself; a rule
    // applied to a list item often targets the item's own tag/class.
    try {
      if (_matchesSelf(root, sel)) result = [root, ...result];
    } catch (_) {}
    return _dedupe(result);
  }

  /// Splits a selector into (combinator, compound) segments.
  static List<(String, String)> _cssSegments(String sel) {
    final segments = <(String, String)>[];
    var combinator = ' ';
    var depth = 0;
    String? quote;
    var start = 0;
    var i = 0;
    void push(int end) {
      final seg = sel.substring(start, end).trim();
      if (seg.isNotEmpty) segments.add((combinator, seg));
    }

    while (i < sel.length) {
      final ch = sel[i];
      if (quote != null) {
        if (ch == quote) quote = null;
        i++;
        continue;
      }
      if (ch == "'" || ch == '"') {
        quote = ch;
      } else if (ch == '[' || ch == '(') {
        depth++;
      } else if (ch == ']' || ch == ')') {
        if (depth > 0) depth--;
      } else if (depth == 0 && (ch == '>' || ch == '+' || ch == '~')) {
        push(i);
        combinator = ch;
        i++;
        while (i < sel.length && sel[i] == ' ') {
          i++;
        }
        start = i;
        continue;
      } else if (depth == 0 && ch == ' ') {
        var j = i;
        while (j < sel.length && sel[j] == ' ') {
          j++;
        }
        if (j < sel.length && !'>+~'.contains(sel[j])) {
          push(i);
          combinator = ' ';
          start = j;
        }
        i = j;
        continue;
      }
      i++;
    }
    push(sel.length);
    return segments;
  }

  static (String, List<List<dom.Element> Function(List<dom.Element>)>)
  _stripPseudos(String segment) {
    final filters = <List<dom.Element> Function(List<dom.Element>)>[];
    final plain = StringBuffer();
    final argPseudos = <String>{
      'eq',
      'lt',
      'gt',
      'contains',
      'containsOwn',
      'has',
      'matches',
      'matchesOwn',
    };
    var i = 0;
    while (i < segment.length) {
      final ch = segment[i];
      if (ch == "'" || ch == '"') {
        final quote = ch;
        plain.write(ch);
        i++;
        while (i < segment.length) {
          final c = segment[i++];
          plain.write(c);
          if (c == r'\' && i < segment.length) {
            plain.write(segment[i++]);
          } else if (c == quote) {
            break;
          }
        }
        continue;
      }
      if (ch == '[') {
        // Attribute values can contain colons; copy them verbatim.
        final close = _findBalanced(segment, i, '[', ']');
        if (close < 0) {
          plain.write(segment.substring(i));
          break;
        }
        plain.write(segment.substring(i, close + 1));
        i = close + 1;
        continue;
      }
      if (ch != ':') {
        plain.write(ch);
        i++;
        continue;
      }
      var j = i + 1;
      while (j < segment.length && RegExp(r'[\w-]').hasMatch(segment[j])) {
        j++;
      }
      final name = segment.substring(i + 1, j);
      final takesArg = argPseudos.contains(name);
      final bare = name == 'first' || name == 'last';
      if (!takesArg && !bare) {
        // Keep standard Jsoup/CSS pseudo classes such as :nth-child(...)
        // intact for package:html; copy a parenthesised argument whole.
        plain.write(segment.substring(i, j));
        if (j < segment.length && segment[j] == '(') {
          final close = _findBalanced(segment, j, '(', ')');
          if (close < 0) {
            plain.write(segment.substring(j));
            break;
          }
          plain.write(segment.substring(j, close + 1));
          i = close + 1;
        } else {
          i = j;
        }
        continue;
      }
      if (takesArg && j < segment.length && segment[j] == '(') {
        final close = _findBalanced(segment, j, '(', ')');
        if (close < 0) {
          plain.write(segment.substring(i));
          break;
        }
        final arg = segment.substring(j + 1, close).trim();
        filters.add(_pseudoFilter(name, arg));
        i = close + 1;
        continue;
      }
      if (bare && (j >= segment.length || segment[j] != '(')) {
        filters.add(
          name == 'first'
              ? (els) => els.where((el) => _siblingIndex(el) == 0).toList()
              : (els) => els
                    .where((el) => _siblingIndex(el) == _siblingCount(el) - 1)
                    .toList(),
        );
        i = j;
        continue;
      }
      plain.write(segment.substring(i, j));
      i = j;
    }
    return (plain.toString().trim(), filters);
  }

  static List<dom.Element> Function(List<dom.Element>) _pseudoFilter(
    String name,
    String arg,
  ) {
    switch (name) {
      case 'eq':
        final n = int.tryParse(arg);
        return (els) => els.where((el) {
          if (n == null) return false;
          final index = _siblingIndex(el);
          final wanted = n < 0 ? _siblingCount(el) + n : n;
          return index == wanted;
        }).toList();
      case 'lt':
        final n = int.tryParse(arg);
        return (els) =>
            els.where((el) => n != null && _siblingIndex(el) < n).toList();
      case 'gt':
        final n = int.tryParse(arg);
        return (els) =>
            els.where((el) => n != null && _siblingIndex(el) > n).toList();
      case 'contains':
        final needle = _collapse(_unquote(arg)).toLowerCase();
        return (els) => els
            .where((el) => elementText(el).toLowerCase().contains(needle))
            .toList();
      case 'containsOwn':
        final needle = _collapse(_unquote(arg)).toLowerCase();
        return (els) => els
            .where((el) => ownText(el).toLowerCase().contains(needle))
            .toList();
      case 'has':
        return (els) =>
            els.where((el) => _cssSelect(el, arg).isNotEmpty).toList();
      case 'matches':
      case 'matchesOwn':
        RegExp? re;
        try {
          re = RegExp(_unquote(arg));
        } catch (_) {
          re = null;
        }
        return (els) => els.where((el) {
          if (re == null) return false;
          final text = name == 'matches' ? elementText(el) : ownText(el);
          return re.hasMatch(text);
        }).toList();
      default:
        return (els) => els;
    }
  }

  static int _siblingIndex(dom.Element el) {
    final parent = el.parent;
    if (parent == null) return 0;
    return parent.children.indexOf(el);
  }

  static int _siblingCount(dom.Element el) {
    final parent = el.parent;
    if (parent == null || parent.children.isEmpty) return 1;
    return parent.children.length;
  }

  static int _findBalanced(
    String source,
    int open,
    String opening,
    String closing,
  ) {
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
        continue;
      }
      if (ch == "'" || ch == '"') {
        quote = ch;
      } else if (ch == opening) {
        depth++;
      } else if (ch == closing) {
        depth--;
        if (depth == 0) return i;
      }
    }
    return -1;
  }

  static bool _matchesSelf(dom.Element el, String selector) {
    // package:html has no Element.matches; test via a detached parent
    // is unreliable, so cover the common simple selectors directly.
    final s = selector.trim();
    if (RegExp(r'^[A-Za-z][\w-]*$').hasMatch(s)) {
      return el.localName == s.toLowerCase();
    }
    if (RegExp(r'^\.[\w-]+$').hasMatch(s)) {
      return el.classes.contains(s.substring(1));
    }
    if (RegExp(r'^#[\w-]+$').hasMatch(s)) return el.id == s.substring(1);
    final compound = RegExp(r'^([A-Za-z][\w-]*)((?:\.[\w-]+)+)$').firstMatch(s);
    if (compound != null) {
      if (el.localName != compound.group(1)!.toLowerCase()) return false;
      return compound
          .group(2)!
          .split('.')
          .where((c) => c.isNotEmpty)
          .every(el.classes.contains);
    }
    return false;
  }

  static String _unquote(String s) {
    final t = s.trim();
    if (t.length >= 2 &&
        ((t.startsWith("'") && t.endsWith("'")) ||
            (t.startsWith('"') && t.endsWith('"')))) {
      return t.substring(1, t.length - 1);
    }
    return t;
  }

  // ---------------------------------------------------------- XPath rule
  //
  // Self-written subset (no XPath dependency in the project): child /
  // descendant (`//`) / parent / ancestor / following-sibling /
  // preceding-sibling / self axes, tag and `*` node tests, predicates
  // `[@a='v']`, `[@a]`, `[contains(@a,'v')]`, `[contains(text(),'v')]`,
  // `[contains(.,'v')]`, `[text()='v']`, `[n]`, `[last()]`,
  // `[position()=n]` (joined by `and`), union `|`, and terminal
  // `@attr` / `text()` / `string(.)`. Full XPath 1.0 functions and
  // arithmetic are out of scope and simply match nothing.

  static List<dynamic> _xpathRule(String rule, dynamic content) {
    final root = _rootElement(content);
    if (root == null) return const <dynamic>[];
    var expr = rule.trim();
    // `(//div)[1]` grouping: evaluate inside, then index the whole set.
    String? groupIndex;
    var groupRest = '';
    if (expr.startsWith('(')) {
      final close = _matchingParen(expr, 0);
      if (close > 0) {
        final rest = expr.substring(close + 1).trim();
        final m = RegExp(r'^\[([^\]]+)\](.*)$').firstMatch(rest);
        if (m != null) {
          groupIndex = m.group(1);
          groupRest = (m.group(2) ?? '').trim();
          expr = expr.substring(1, close).trim();
        }
      }
    }
    final unions = _splitTopLevelChar(expr, '|');
    var results = <dynamic>[];
    for (final part in unions) {
      results.addAll(_xpathPath(part.trim(), root));
    }
    // Dedupe elements, keep strings as-is.
    final seen = <dom.Element>{};
    results = results.where((r) {
      if (r is RuleElement) return seen.add(r.element);
      return true;
    }).toList();
    if (groupIndex != null) {
      final els = results
          .whereType<RuleElement>()
          .map((e) => e.element)
          .toList();
      if (els.length == results.length) {
        // XPath group positions are 1-based.
        final n = int.tryParse(groupIndex.trim());
        final picked = n == null
            ? _applyIndex(els, groupIndex)
            : _applyIndex(els, '${n < 0 ? n : n - 1}');
        if (groupRest.isEmpty) {
          return picked.map(RuleElement.new).toList();
        }
        // Trailing steps after the group, e.g. `(//li/a)[2]/text()`.
        final out = <dynamic>[];
        for (final el in picked) {
          out.addAll(_xpathPath('.$groupRest', el));
        }
        return out;
      }
      final n = int.tryParse(groupIndex.trim());
      if (n != null) {
        final i = n < 0 ? results.length + n : n - 1;
        return (i >= 0 && i < results.length) ? [results[i]] : const [];
      }
    }
    return results;
  }

  static int _matchingParen(String s, int open) {
    var depth = 0;
    String? quote;
    for (var i = open; i < s.length; i++) {
      final ch = s[i];
      if (quote != null) {
        if (ch == quote) quote = null;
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

  static List<String> _splitTopLevelChar(String s, String ch) {
    final parts = <String>[];
    var depth = 0;
    String? quote;
    var start = 0;
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (quote != null) {
        if (c == quote) quote = null;
      } else if (c == "'" || c == '"') {
        quote = c;
      } else if (c == '[' || c == '(') {
        depth++;
      } else if (c == ']' || c == ')') {
        if (depth > 0) depth--;
      } else if (c == ch && depth == 0) {
        // `||` is a rule connector, handled before XPath; a lone `|`
        // here is union. Skip if doubled.
        if (i + 1 < s.length && s[i + 1] == ch) continue;
        if (i > 0 && s[i - 1] == ch) continue;
        parts.add(s.substring(start, i));
        start = i + 1;
      }
    }
    parts.add(s.substring(start));
    return parts;
  }

  static List<dynamic> _xpathPath(String expr, dom.Element root) {
    var path = expr.trim();
    if (path.isEmpty) return const <dynamic>[];
    if (path.startsWith('string(') && path.endsWith(')')) {
      final inner = _xpathPath(path.substring(7, path.length - 1), root);
      return inner.map((r) => r is RuleElement ? r.text : '$r').toList();
    }
    // Tokenize into steps with their axis separator.
    final steps = <(bool, String)>[]; // (descendant?, step)
    var i = 0;
    var descendant = false;
    var absolute = false;
    if (path.startsWith('.//')) {
      descendant = true;
      i = 3;
    } else if (path.startsWith('//')) {
      descendant = true;
      i = 2;
    } else if (path.startsWith('./')) {
      i = 2;
    } else if (path.startsWith('/')) {
      i = 1;
      absolute = true;
      // Absolute path: restart from the document element. The first step
      // usually names that root element itself (`/html/...`), so it is
      // consumed below instead of being applied as a child axis step.
      var top = root;
      while (top.parent != null) {
        top = top.parent!;
      }
      root = top;
      steps.add((false, '__self__'));
    }
    var depth = 0;
    String? quote;
    var start = i;
    while (i <= path.length) {
      if (i == path.length || (path[i] == '/' && depth == 0 && quote == null)) {
        final step = path.substring(start, i).trim();
        if (step.isNotEmpty) steps.add((descendant, step));
        if (i == path.length) break;
        if (i + 1 < path.length && path[i + 1] == '/') {
          descendant = true;
          i += 2;
        } else {
          descendant = false;
          i += 1;
        }
        start = i;
        continue;
      }
      final ch = path[i];
      if (quote != null) {
        if (ch == quote) quote = null;
      } else if (ch == "'" || ch == '"') {
        quote = ch;
      } else if (ch == '[' || ch == '(') {
        depth++;
      } else if (ch == ']' || ch == ')') {
        if (depth > 0) depth--;
      }
      i++;
    }

    if (absolute) {
      final first = steps.indexWhere((s) => s.$2 != '__self__');
      if (first >= 0) {
        var name = steps[first].$2;
        final lower = name.toLowerCase();
        if (lower.startsWith('self::')) {
          name = name.substring(6).trim();
          steps[first] = (steps[first].$1, name);
          if (name == root.localName?.toLowerCase() || name == '*') {
            steps.removeAt(first);
          }
        } else {
          final bare = name.split('[').first.trim().toLowerCase();
          if (bare == root.localName?.toLowerCase() || bare == '*') {
            steps.removeAt(first);
          }
        }
      }
    }

    var current = <dom.Element>[root];
    for (var s = 0; s < steps.length; s++) {
      final (desc, step) = steps[s];
      final isLast = s == steps.length - 1;
      if (step == '__self__') continue;
      if (step == '..') {
        current = _dedupe([
          for (final el in current)
            if (el.parent != null) el.parent!,
        ]);
        continue;
      }
      if (step == '.') continue;
      // Terminal value steps.
      if (isLast && step.startsWith('@')) {
        final attr = step.substring(1).trim();
        return current
            .map(
              (el) =>
                  el.attributes[attr] ??
                  el.attributes[attr.toLowerCase()] ??
                  '',
            )
            .toList();
      }
      if (isLast && (step == 'text()' || step.startsWith('text()['))) {
        return current.map(elementText).toList();
      }
      current = _xpathStep(current, step, descendant: desc);
      if (current.isEmpty) break;
    }
    return current.map(RuleElement.new).toList();
  }

  static List<dom.Element> _xpathStep(
    List<dom.Element> contexts,
    String step, {
    required bool descendant,
  }) {
    var body = step.trim();
    // Predicates.
    final predicates = <String>[];
    while (body.endsWith(']')) {
      final open = body.lastIndexOf('[');
      if (open < 0) break;
      predicates.insert(0, body.substring(open + 1, body.length - 1).trim());
      body = body.substring(0, open).trim();
    }
    // Axis.
    var axis = descendant ? 'descendant' : 'child';
    final axisMatch = RegExp(r'^([\w-]+)::(.+)$').firstMatch(body);
    if (axisMatch != null) {
      axis = axisMatch.group(1)!;
      body = axisMatch.group(2)!.trim();
    }
    final test = body.toLowerCase();
    bool matches(dom.Element el) =>
        test == '*' || test == 'node()' || el.localName == test;

    final out = <dom.Element>[];
    for (final ctx in contexts) {
      List<dom.Element> pool;
      switch (axis) {
        case 'descendant':
        case 'descendant-or-self':
          pool = [if (axis == 'descendant-or-self') ctx, ..._descendants(ctx)];
          // `//tag` also matches the context itself in item-relative
          // rules when the item is the tag (common for chapter links).
          if (matches(ctx) && !pool.contains(ctx)) pool = [ctx, ...pool];
        case 'child':
          pool = List.of(ctx.children);
        case 'parent':
          pool = [if (ctx.parent != null) ctx.parent!];
        case 'ancestor':
        case 'ancestor-or-self':
          pool = [];
          var p = axis == 'ancestor-or-self' ? ctx : ctx.parent;
          while (p != null) {
            pool.add(p);
            p = p.parent;
          }
        case 'following-sibling':
          final parent = ctx.parent;
          pool = parent == null
              ? const []
              : parent.children.skipWhile((e) => e != ctx).skip(1).toList();
        case 'preceding-sibling':
          final parent = ctx.parent;
          pool = parent == null
              ? const []
              : parent.children.takeWhile((e) => e != ctx).toList();
        case 'self':
          pool = [ctx];
        default:
          pool = const [];
      }
      var matched = pool.where(matches).toList();
      for (final pred in predicates) {
        matched = _xpathPredicate(matched, pred);
      }
      out.addAll(matched);
    }
    return _dedupe(out);
  }

  static List<dom.Element> _xpathPredicate(
    List<dom.Element> items,
    String predicate,
  ) {
    var result = items;
    for (final rawPart in _splitAnd(predicate)) {
      final part = rawPart.trim();
      final pos = int.tryParse(part);
      if (pos != null) {
        // XPath positions are 1-based, per context group.
        result = (pos >= 1 && pos <= result.length)
            ? [result[pos - 1]]
            : const [];
        continue;
      }
      if (part == 'last()') {
        result = result.isEmpty ? const [] : [result.last];
        continue;
      }
      final posEq = RegExp(r'^position\(\)\s*=\s*(\d+)$').firstMatch(part);
      if (posEq != null) {
        final n = int.parse(posEq.group(1)!);
        result = (n >= 1 && n <= result.length) ? [result[n - 1]] : const [];
        continue;
      }
      final contains = RegExp(
        r"""^contains\(\s*(@[\w-]+|text\(\)|\.)\s*,\s*(.+)\)$""",
      ).firstMatch(part);
      if (contains != null) {
        final what = contains.group(1)!;
        final needle = _unquote(contains.group(2)!.trim());
        result = result.where((el) {
          if (what.startsWith('@')) {
            return (el.attributes[what.substring(1)] ?? '').contains(needle);
          }
          return elementText(el).contains(needle);
        }).toList();
        continue;
      }
      final eq = RegExp(r"""^(@[\w-]+|text\(\)|\.)\s*=\s*(.+)$""")
          .firstMatch(part);
      if (eq != null) {
        final what = eq.group(1)!;
        final needle = _unquote(eq.group(2)!.trim());
        result = result.where((el) {
          if (what.startsWith('@')) {
            return (el.attributes[what.substring(1)] ?? '') == needle;
          }
          return elementText(el) == needle;
        }).toList();
        continue;
      }
      final attrOnly = RegExp(r'^@([\w-]+)$').firstMatch(part);
      if (attrOnly != null) {
        result = result
            .where((el) => el.attributes.containsKey(attrOnly.group(1)))
            .toList();
        continue;
      }
      // Unsupported predicate: match nothing rather than everything.
      return const [];
    }
    return result;
  }

  static List<String> _splitAnd(String s) {
    final parts = <String>[];
    var depth = 0;
    String? quote;
    var start = 0;
    var i = 0;
    while (i < s.length) {
      final ch = s[i];
      if (quote != null) {
        if (ch == quote) quote = null;
        i++;
        continue;
      }
      if (ch == "'" || ch == '"') {
        quote = ch;
      } else if (ch == '(' || ch == '[') {
        depth++;
      } else if (ch == ')' || ch == ']') {
        if (depth > 0) depth--;
      } else if (depth == 0 && s.startsWith(' and ', i)) {
        parts.add(s.substring(start, i));
        i += 5;
        start = i;
        continue;
      }
      i++;
    }
    parts.add(s.substring(start));
    return parts;
  }
}

class _LegadoIndexSpec {
  const _LegadoIndexSpec(this.exclude, this.items);
  final bool exclude;
  final List<Object> items;
}

class _LegadoIndexSlice {
  const _LegadoIndexSlice(this.start, this.end, this.step);
  final int? start;
  final int? end;
  final int step;
}
