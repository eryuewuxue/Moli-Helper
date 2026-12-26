import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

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
    // Bare tag selector chain (`a@text`, `div.book@html`, `span[0]@text`).
    if (r.contains('@') &&
        RegExp(r'^[A-Za-z][\w-]*([.#][\w-]+)*(\[[^\]]*\])?$').hasMatch(first)) {
      return true;
    }
    return false;
  }

  /// Splits [rule] on a top-level connector (`&&`, `||`, `%%`).
  /// Connectors inside `{{...}}`, quotes or `[...]` are not split.
  /// Returns null when there is no top-level connector.
  static (String, List<String>)? splitConnectors(String rule) {
    for (final op in const ['&&', '||', '%%']) {
      final parts = _splitTopLevel(rule, op);
      if (parts.length > 1) return (op, parts);
    }
    return null;
  }

  static List<String> _splitTopLevel(String s, String op) {
    final parts = <String>[];
    var depth = 0;
    var braceDepth = 0;
    String? quote;
    var start = 0;
    var i = 0;
    while (i < s.length) {
      final ch = s[i];
      if (quote != null) {
        if (ch == quote && (i == 0 || s[i - 1] != r'\')) quote = null;
        i++;
        continue;
      }
      if (ch == "'" || ch == '"') {
        quote = ch;
      } else if (ch == '[' || ch == '(') {
        depth++;
      } else if (ch == ']' || ch == ')') {
        if (depth > 0) depth--;
      } else if (s.startsWith('{{', i)) {
        braceDepth++;
        i += 2;
        continue;
      } else if (s.startsWith('}}', i)) {
        if (braceDepth > 0) braceDepth--;
        i += 2;
        continue;
      } else if (depth == 0 && braceDepth == 0 && s.startsWith(op, i)) {
        parts.add(s.substring(start, i).trim());
        i += op.length;
        start = i;
        continue;
      }
      i++;
    }
    parts.add(s.substring(start).trim());
    return parts.where((p) => p.isNotEmpty).toList();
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
    if (r.startsWith('//') || r.startsWith('.//') || r.startsWith('(/')) {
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

  static String _takeValue(dom.Element el, String value) {
    switch (value.toLowerCase()) {
      case 'text':
        return elementText(el);
      case 'owntext':
        return _collapse(
          el.nodes.whereType<dom.Text>().map((t) => t.text).join(' '),
        );
      case 'textnodes':
        return el.nodes
            .whereType<dom.Text>()
            .map((t) => _collapse(t.text))
            .where((t) => t.isNotEmpty)
            .join('\n');
      case 'html':
        return el.innerHtml.trim();
      case 'all':
        return el.outerHtml.trim();
      default:
        return el.attributes[value] ?? el.attributes[value.toLowerCase()] ?? '';
    }
  }

  static String _collapse(String s) =>
      s.replaceAll(RegExp(r'[ \t\u00a0]+'), ' ').trim();

  /// Jsoup-like text: block boundaries and `<br>` become newlines,
  /// runs of spaces collapse, blank lines drop.
  static String elementText(dom.Element el) {
    final buf = StringBuffer();
    void walk(dom.Node node) {
      if (node is dom.Text) {
        buf.write(node.text.replaceAll('\u00a0', ' '));
        return;
      }
      if (node is dom.Element) {
        final tag = node.localName ?? '';
        if (tag == 'script' || tag == 'style') return;
        if (tag == 'br') {
          buf.write('\n');
          return;
        }
        final block = _blockTags.contains(tag);
        if (block) buf.write('\n');
        for (final child in node.nodes) {
          walk(child);
        }
        if (block) buf.write('\n');
      }
    }

    walk(el);
    final lines = buf
        .toString()
        .split('\n')
        .map((l) => l.replaceAll(RegExp(r'[ \t]+'), ' ').trim())
        .where((l) => l.isNotEmpty);
    return lines.join('\n');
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
    if (spec == null || spec.trim().isEmpty) return items;
    final s = spec.trim();
    int norm(int i) => i < 0 ? items.length + i : i;
    if (s.startsWith('!')) {
      final drop = <int>{};
      for (final part in s.substring(1).split(',')) {
        final i = int.tryParse(part.trim());
        if (i != null) drop.add(norm(i));
      }
      return [
        for (var i = 0; i < items.length; i++)
          if (!drop.contains(i)) items[i],
      ];
    }
    if (s.contains(':')) {
      final bits = s.split(':');
      final from = bits[0].trim().isEmpty
          ? 0
          : norm(int.tryParse(bits[0].trim()) ?? 0);
      final to = bits.length < 2 || bits[1].trim().isEmpty
          ? items.length
          : norm(int.tryParse(bits[1].trim()) ?? items.length);
      final a = from.clamp(0, items.length);
      final b = to.clamp(a, items.length);
      return items.sublist(a, b);
    }
    final out = <dom.Element>[];
    for (final part in s.split(',')) {
      final i = int.tryParse(part.trim());
      if (i == null) continue;
      final n = norm(i);
      if (n >= 0 && n < items.length) out.add(items[n]);
    }
    return out;
  }

  /// Splits a trailing `[index]` off a selector segment.
  static (String, String?) _splitBracketIndex(String segment) {
    final s = segment.trim();
    if (!s.endsWith(']')) return (s, null);
    final open = s.lastIndexOf('[');
    if (open < 0) return (s, null);
    final inside = s.substring(open + 1, s.length - 1).trim();
    if (!RegExp(r'^[!]?-?\d+([:,]-?\d*)?$').hasMatch(inside) &&
        !RegExp(r'^:\d+$').hasMatch(inside)) {
      return (s, null);
    }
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
    return current.map((el) => _takeValue(el, value!)).toList();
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
    final lower = body.toLowerCase();
    List<dom.Element> found;
    if (lower == 'children' || lower.startsWith('children.')) {
      found = List.of(ctx.children);
      if (index == null && body.contains('.')) {
        index = body.substring(body.indexOf('.') + 1);
      }
    } else if (lower.startsWith('class.')) {
      var rest = body.substring(6).trim();
      // Dot index: class.name.0 / class.name.-1 / class.name.0:3
      final dotIdx = RegExp(r'\.(!?-?\d+(?::\d*)?)$').firstMatch(rest);
      if (index == null && dotIdx != null) {
        index = dotIdx.group(1);
        rest = rest.substring(0, dotIdx.start);
      }
      final names = rest.split(RegExp(r'\s+')).where((n) => n.isNotEmpty);
      found = _descendants(ctx)
          .where((el) => names.every(el.classes.contains))
          .toList();
    } else if (lower.startsWith('id.')) {
      var rest = body.substring(3).trim();
      final dotIdx = RegExp(r'\.(!?-?\d+(?::\d*)?)$').firstMatch(rest);
      if (index == null && dotIdx != null) {
        index = dotIdx.group(1);
        rest = rest.substring(0, dotIdx.start);
      }
      found = _descendants(ctx).where((el) => el.id == rest).toList();
      if (ctx.id == rest) found = [ctx, ...found];
    } else if (lower.startsWith('tag.')) {
      var rest = body.substring(4).trim();
      final dotIdx = RegExp(r'\.(!?-?\d+(?::\d*)?)$').firstMatch(rest);
      if (index == null && dotIdx != null) {
        index = dotIdx.group(1);
        rest = rest.substring(0, dotIdx.start);
      }
      final tag = rest.toLowerCase();
      found = _descendants(ctx)
          .where((el) => tag == '*' || el.localName == tag)
          .toList();
    } else if (lower.startsWith('text.')) {
      var keyword = body.substring(5).trim();
      final dotIdx = RegExp(r'\.(!?-?\d+)$').firstMatch(keyword);
      if (index == null && dotIdx != null) {
        index = dotIdx.group(1);
        keyword = keyword.substring(0, dotIdx.start);
      }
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
    return elements.map((el) => _takeValue(el, value!)).toList();
  }

  /// CSS selection with the Jsoup pseudo-classes book sources use
  /// (`:eq`, `:lt`, `:gt`, `:first`, `:last`, `:contains`,
  /// `:containsOwn`, `:has`) layered over package:html's selector
  /// engine. Unsupported selectors yield no matches instead of throwing.
  static List<dom.Element> _cssSelect(dom.Element root, String selector) {
    final sel = selector.trim();
    if (sel.isEmpty) return const <dom.Element>[];
    if (!RegExp(r':(eq|lt|gt|first|last|containsOwn|contains|has)\b')
        .hasMatch(sel)) {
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
    final pseudo = RegExp(
      r':(eq|lt|gt|first|last|containsOwn|contains|has)\(([^()]*)\)|:((?:first|last))(?![\w-])',
    );
    final plain = segment.replaceAllMapped(pseudo, (m) {
      final name = m.group(1) ?? m.group(3) ?? '';
      final arg = (m.group(2) ?? '').trim();
      switch (name) {
        case 'eq':
          final n = int.tryParse(arg) ?? 0;
          filters.add((els) => _applyIndex(els, '$n'));
        case 'lt':
          final n = int.tryParse(arg) ?? 0;
          filters.add((els) => els.take(n).toList());
        case 'gt':
          final n = int.tryParse(arg) ?? 0;
          filters.add((els) => els.skip(n + 1).toList());
        case 'first':
          filters.add((els) => els.take(1).toList());
        case 'last':
          filters.add((els) => els.isEmpty ? els : [els.last]);
        case 'contains':
          final kw = _unquote(arg);
          filters.add(
            (els) => els.where((el) => elementText(el).contains(kw)).toList(),
          );
        case 'containsOwn':
          final kw = _unquote(arg);
          filters.add(
            (els) => els.where((el) {
              final own = el.nodes
                  .whereType<dom.Text>()
                  .map((t) => t.text)
                  .join();
              return own.contains(kw);
            }).toList(),
          );
        case 'has':
          filters.add(
            (els) => els.where((el) => _cssSelect(el, arg).isNotEmpty).toList(),
          );
      }
      return '';
    }).trim();
    return (plain, filters);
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
      // Absolute path: restart from the document element.
      var top = root;
      while (top.parent != null) {
        top = top.parent!;
      }
      root = top;
      // The first step usually names the root element itself (html).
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
