import 'dart:convert';

import 'book_source.dart';
import 'legado_js.dart';
import 'legado_js_bridge.dart';
import 'legado_rule_parser.dart';

export 'legado_rule_parser.dart' show RuleElement;
import 'source_http.dart';
import 'source_verification.dart';

/// A source rule or network step failed in a way worth showing to the user.
class SourceRuleException implements Exception {
  SourceRuleException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Parsed Legado url,{json} request specification.
class SourceUrlSpec {
  SourceUrlSpec({
    required this.url,
    this.method = 'GET',
    this.body,
    this.headers = const <String, String>{},
    this.charset,
    this.optionsJson,
  });

  final String url;
  final String method;
  final String? body;
  final Map<String, String> headers;
  final String? charset;
  final String? optionsJson;

  String encode() => optionsJson == null ? url : '$url,$optionsJson';
}

class SourceBookItem {
  const SourceBookItem({
    required this.sourceUrl,
    required this.title,
    this.author = '',
    this.coverUrl = '',
    this.intro = '',
    this.kind = '',
    this.lastChapter = '',
    this.wordCount = '',
    this.bookUrl = '',
  });

  final String sourceUrl;
  final String title;
  final String author;
  final String coverUrl;
  final String intro;
  final String kind;
  final String lastChapter;
  final String wordCount;
  final String bookUrl;

  String get dedupeKey => '$sourceUrl|$bookUrl';
}

class SourceCategory {
  const SourceCategory({
    required this.title,
    this.url = '',
    this.type = '',
    this.chars = const <String>[],
    this.defaultValue = '',
    this.action = '',
    this.flexGrow,
    this.flexBasisPercent,
    this.wrapBefore = false,
  });

  final String title;
  final String url;
  final String type;
  final List<String> chars;
  final String defaultValue;
  final String action;

  /// Legado exploreKinds `style` weight (FlexChildStyle):
  /// `layout_flexGrow` / `layout_flexBasisPercent` /
  /// `layout_wrapBefore`. Null when the source gives no style;
  /// the discover filter bars then default to two per row.
  final double? flexGrow;
  final double? flexBasisPercent;
  final bool wrapBefore;

  bool get isSelect => type == 'select' || action.isNotEmpty;
}

class SourceBookInfo {
  const SourceBookInfo({
    required this.bookUrl,
    required this.tocUrl,
    required this.name,
    this.author = '',
    this.coverUrl = '',
    this.intro = '',
    this.kind = '',
    this.lastChapter = '',
    this.wordCount = '',
  });

  final String bookUrl;
  final String tocUrl;
  final String name;
  final String author;
  final String coverUrl;
  final String intro;
  final String kind;
  final String lastChapter;
  final String wordCount;
}

class SourceChapterItem {
  const SourceChapterItem({
    required this.title,
    required this.locator,
    this.updateTime = '',
  });

  final String title;
  final String locator;
  final String updateTime;
}

/// Evaluates one Legado book source: rule strings (JS, templates, JSONPath),
/// HTTP requests with URL options, and the standard search/explore/bookInfo/
/// toc/content pipeline.
class LegadoEngine {
  LegadoEngine(
    this.source, {
    String? Function()? readVariable,
    void Function(String value)? writeVariable,
    String? Function()? readLoginInfo,
    void Function(String value)? writeLoginInfo,
  }) : _readVariable = readVariable ?? (() => null),
       _writeVariable = writeVariable ?? ((_) {}),
       _readLoginInfo = readLoginInfo,
       _writeLoginInfo = writeLoginInfo;

  final BookSource source;
  final String? Function() _readVariable;
  final void Function(String value) _writeVariable;
  final String? Function()? _readLoginInfo;
  final void Function(String value)? _writeLoginInfo;

  LegadoJs? _js;

  /// Replay cache for JS-issued HTTP and this operation's page
  /// fetches; cleared at the start of every public operation.
  final JsAjaxCache _ajaxCache = JsAjaxCache();

  /// Captcha answers for this operation (java.getVerificationCode).
  final JsVerificationCache _verificationCache = JsVerificationCache();
  int _operationDepth = 0;
  int _loginCheckDepth = 0;
  DateTime? _operationDeadline;

  /// Last page URL fetched, for resolving relative ajax URLs and
  /// the `baseUrl` binding.
  String _currentBaseUrl = '';

  LegadoJs get js => _js ??= LegadoJs(
    jsLib: source.jsLib,
    sourceKey: source.key,
    readVariable: _readVariable,
    writeVariable: _writeVariable,
    ajaxCache: _ajaxCache,
    verificationCache: _verificationCache,
    resolveAjaxUrl: _resolveAjaxUrl,
    ajaxBaseHeaders: source.header,
    cookieGet: (url) {
      if (!source.enabledCookieJar) return '';
      final uri = Uri.tryParse(resolveUrl(url));
      return uri == null ? '' : SourceHttp.cookieJar.cookieForJs(uri);
    },
    cookieSet: (url, cookie) {
      if (!source.enabledCookieJar) return;
      final uri = Uri.tryParse(resolveUrl(url));
      if (uri != null) SourceHttp.cookieJar.storeFromJs(uri, cookie);
    },
    cookieRemove: (url) {
      final uri = Uri.tryParse(resolveUrl(url));
      if (uri != null) SourceHttp.cookieJar.removeFor(uri);
    },
    readLoginInfo: _readLoginInfo,
    writeLoginInfo: _writeLoginInfo,
  );

  String _resolveAjaxUrl(String raw) {
    final s = raw.trim();
    if (s.isEmpty ||
        s.startsWith('http://') ||
        s.startsWith('https://') ||
        s.startsWith('//')) {
      return resolveUrl(s);
    }
    if (_currentBaseUrl.isNotEmpty) {
      try {
        return Uri.parse(_currentBaseUrl).resolve(s).toString();
      } catch (_) {}
    }
    return resolveUrl(s);
  }

  void dispose() {
    _js?.dispose();
    _js = null;
  }

  // --------------------------------------------------------------- URLs

  String resolveUrl(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return s;
    if (s.startsWith('http://') || s.startsWith('https://')) return s;
    final base = source.bookSourceUrl.trim();
    if (s.startsWith('//')) {
      final scheme = Uri.tryParse(base)?.scheme ?? 'https';
      return '$scheme:$s';
    }
    try {
      final b = Uri.parse(base.endsWith('/') ? base : '$base/');
      return b.resolve(s).toString();
    } catch (_) {
      return s;
    }
  }

  /// Splits a Legado URL (url,{json options}) into a request spec.
  SourceUrlSpec parseUrlSpec(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return SourceUrlSpec(url: '');
    var urlPart = text;
    String? optionsJson;
    var options = <String, dynamic>{};
    var idx = text.lastIndexOf(',{');
    while (idx >= 0) {
      final candidate = text.substring(idx + 1);
      try {
        final decoded = jsonDecode(candidate);
        if (decoded is Map) {
          options = Map<String, dynamic>.from(decoded);
          optionsJson = candidate;
          urlPart = text.substring(0, idx).trim();
          break;
        }
      } catch (_) {}
      idx = text.lastIndexOf(',{', idx - 1);
    }
    final method = (options['method'] ?? 'GET').toString().toUpperCase();
    final headers = <String, String>{};
    final rawHeaders = options['headers'];
    if (rawHeaders is Map) {
      for (final e in rawHeaders.entries) {
        headers[e.key.toString()] = e.value.toString();
      }
    }
    final type = options['type']?.toString();
    if (type != null &&
        type.isNotEmpty &&
        !headers.containsKey('Content-Type')) {
      if (type == 'text/plain' || type == 'json' || type == 'form') {
        headers['Content-Type'] = type == 'json'
            ? 'application/json'
            : 'text/plain';
      }
    }
    return SourceUrlSpec(
      url: resolveUrl(urlPart),
      method: method,
      body: options['body']?.toString(),
      headers: headers,
      charset: options['charset']?.toString(),
      optionsJson: optionsJson,
    );
  }

  // ----------------------------------------------------------- rule values

  String stringify(dynamic value) {
    if (value == null) return '';
    if (value is String) return value;
    if (value is RuleElement) return value.text;
    if (value is num || value is bool) return value.toString();
    try {
      return jsonEncode(value);
    } catch (_) {
      return value.toString();
    }
  }

  /// Converts a rule result into a JS-friendly value: elements become
  /// their outer HTML, single-element lists unwrap.
  static dynamic _jsValue(dynamic value) {
    if (value is RuleElement) return value.outerHtml;
    if (value is List) {
      final converted = value.map(_jsValue).toList();
      return converted.length == 1 ? converted.single : converted;
    }
    return value;
  }

  static bool _isEmptyValue(dynamic v) {
    if (v == null) return true;
    if (v is String) return v.trim().isEmpty;
    if (v is List) return v.isEmpty || v.every(_isEmptyValue);
    return false;
  }

  /// Evaluates a rule: connectors (`&&`/`||`/`%%`), JS (`@js:`/`<js>`,
  /// also chained after a selector rule), templates, JSONPath,
  /// Default/CSS/XPath/regex selector rules, `##` replace suffix, or a
  /// literal. Selector rules return every match as a list.
  dynamic evaluate(
    String rawRule, {
    dynamic result,
    Map<String, dynamic>? extra,
  }) {
    final text = rawRule.trim();
    if (text.isEmpty) return null;

    // Whole-rule JS.
    if (text.startsWith('@js:')) {
      final bindings = <String, dynamic>{
        'baseUrl': _currentBaseUrl,
        ...?extra,
        'result': _jsValue(result),
      };
      return js.eval(text.substring(4).trim(), bindings: bindings);
    }
    if (text.startsWith('<js>')) {
      final end = text.indexOf('</js>');
      if (end >= 0) {
        final bindings = <String, dynamic>{
          'baseUrl': _currentBaseUrl,
          ...?extra,
          'result': _jsValue(result),
        };
        dynamic value = js.eval(text.substring(4, end), bindings: bindings);
        final suffix = text.substring(end + 5).trim();
        if (suffix.isNotEmpty) {
          value = _applySuffix(value, suffix, extra: extra);
        }
        return value;
      }
    }
    // Chained JS after a selector/template rule: `class.x@text@js:...`
    // or `class.x@html<js>...</js>`.
    final jsAt = text.indexOf('@js:');
    if (jsAt > 0) {
      final left = evaluate(
        text.substring(0, jsAt),
        result: result,
        extra: extra,
      );
      final bindings = <String, dynamic>{
        'baseUrl': _currentBaseUrl,
        ...?extra,
        'result': _jsValue(left),
      };
      return js.eval(text.substring(jsAt + 4).trim(), bindings: bindings);
    }
    final tagAt = text.indexOf('<js>');
    if (tagAt > 0) {
      final end = text.indexOf('</js>', tagAt);
      if (end >= 0) {
        final left = evaluate(
          text.substring(0, tagAt),
          result: result,
          extra: extra,
        );
        final bindings = <String, dynamic>{
          'baseUrl': _currentBaseUrl,
          ...?extra,
          'result': _jsValue(left),
        };
        dynamic value = js.eval(
          text.substring(tagAt + 4, end),
          bindings: bindings,
        );
        final suffix = text.substring(end + 5).trim();
        if (suffix.isNotEmpty) {
          value = _applySuffix(value, suffix, extra: extra);
        }
        return value;
      }
    }

    // Connectors. Pure-regex rules keep their pattern intact.
    if (!text.startsWith(':')) {
      final split = LegadoRuleParser.splitConnectors(text);
      if (split != null) {
        final (op, parts) = split;
        final values = [
          for (final part in parts)
            evaluate(part, result: result, extra: extra),
        ];
        switch (op) {
          case '||':
            for (final v in values) {
              if (!_isEmptyValue(v)) return v;
            }
            return null;
          case '%%':
            final lists = [
              for (final v in values)
                v is List ? v : (v == null ? const <dynamic>[] : [v]),
            ];
            final out = <dynamic>[];
            final maxLen = lists.fold(0, (a, l) => l.length > a ? l.length : a);
            for (var i = 0; i < maxLen; i++) {
              for (final l in lists) {
                if (i < l.length) out.add(l[i]);
              }
            }
            return out;
          default: // &&
            // Single-value string parts concatenate as text
            // (`name&&author`); multi-match parts concatenate lists.
            if (values.every(
              (v) => v is List && v.length <= 1 && v.every((e) => e is String),
            )) {
              return values
                  .map((v) => (v as List).isEmpty ? '' : v.first as String)
                  .join();
            }
            if (values.any((v) => v is List)) {
              return <dynamic>[
                for (final v in values)
                  if (v is List) ...v else ?v,
              ];
            }
            return values.map(stringify).join();
        }
      }
    }

    // `##pattern##replacement` suffix (outside templates).
    final hashAt = _hashSuffixAt(text);
    if (hashAt > 0) {
      final left = evaluate(
        text.substring(0, hashAt),
        result: result,
        extra: extra,
      );
      final joined = left is List
          ? left.map(stringify).join('\n')
          : stringify(left);
      return _applyRegex(joined, text.substring(hashAt));
    }

    if (text.contains('{{')) {
      return _evaluateTemplate(text, result, extra);
    }
    final lower = text.toLowerCase();
    if (lower.startsWith('@json:')) {
      final all = jsonPathAll(
        _maybeDecodeJson(result),
        text.substring(6).trim(),
      );
      return all.isEmpty ? null : all.first;
    }
    if (LegadoRuleParser.isSelectorRule(text)) {
      return LegadoRuleParser.evaluateAll(text, result);
    }
    if (text.startsWith(r'$') || text.startsWith('@')) {
      final all = jsonPathAll(_maybeDecodeJson(result), text);
      return all.isEmpty ? null : all.first;
    }
    return text;
  }

  /// Index of a top-level `##` replace suffix, or -1. `##` inside a
  /// `{{...}}` template does not count.
  static int _hashSuffixAt(String text) {
    var braceDepth = 0;
    for (var i = 0; i + 1 < text.length; i++) {
      if (text.startsWith('{{', i)) {
        braceDepth++;
        i++;
      } else if (text.startsWith('}}', i)) {
        if (braceDepth > 0) braceDepth--;
        i++;
      } else if (braceDepth == 0 && text.startsWith('##', i)) {
        return i;
      }
    }
    return -1;
  }

  String evalString(
    String rawRule, {
    dynamic result,
    Map<String, dynamic>? extra,
  }) {
    final v = evaluate(rawRule, result: result, extra: extra);
    if (v == null) return '';
    if (v is List) {
      if (v.every((e) => e is String || e is num || e is RuleElement)) {
        return v
            .map((e) => e is RuleElement ? e.text : stringify(e).trim())
            .where((e) => e.isNotEmpty)
            .join('\n')
            .trim();
      }
    }
    return stringify(v).trim();
  }

  List<dynamic> evalList(
    String rawRule, {
    dynamic result,
    Map<String, dynamic>? extra,
  }) {
    final text = rawRule.trim();
    // JSONPath list rules return every match, not just the first.
    final lower = text.toLowerCase();
    final isJson =
        lower.startsWith('@json:') ||
        ((text.startsWith(r'$') || text.startsWith('@')) &&
            !LegadoRuleParser.isSelectorRule(text));
    if (isJson &&
        !text.contains('{{') &&
        !text.contains('##') &&
        LegadoRuleParser.splitConnectors(text) == null) {
      final path = lower.startsWith('@json:') ? text.substring(6).trim() : text;
      return jsonPathAll(_maybeDecodeJson(result), path);
    }
    var v = evaluate(rawRule, result: result, extra: extra);
    if (v is String) {
      final t = v.trim();
      if (t.startsWith('[') || t.startsWith('{')) {
        try {
          v = jsonDecode(t);
        } catch (_) {}
      }
    }
    if (v is List) return v;
    if (v is Map || v is RuleElement) return <dynamic>[v];
    return const <dynamic>[];
  }

  dynamic _applySuffix(
    dynamic value,
    String suffix, {
    Map<String, dynamic>? extra,
  }) {
    final s = suffix.trim();
    if (s.isEmpty) return value;
    if (s.startsWith('##')) return _applyRegex(stringify(value), s);
    var v = value;
    if (v is String && (v.trim().startsWith('[') || v.trim().startsWith('{'))) {
      // Only decode when the suffix is a JSON rule; HTML suffixes keep
      // the raw string.
      final lower = s.toLowerCase();
      if (s.startsWith(r'$') || lower.startsWith('@json:')) {
        try {
          v = jsonDecode(v);
        } catch (_) {}
      }
    }
    // Selector / JSONPath / template suffix chained after JS.
    final result = evaluate(s, result: v, extra: extra);
    return result ?? value;
  }

  dynamic _evaluateTemplate(
    String tpl,
    dynamic result,
    Map<String, dynamic>? extra,
  ) {
    final out = StringBuffer();
    var i = 0;
    while (i < tpl.length) {
      final start = tpl.indexOf('{{', i);
      if (start < 0) {
        out.write(tpl.substring(i));
        break;
      }
      out.write(tpl.substring(i, start));
      var j = start + 2;
      var depth = 2;
      while (j < tpl.length && depth > 0) {
        final ch = tpl[j];
        if (ch == '{') depth++;
        if (ch == '}') depth--;
        j++;
      }
      final expr = (depth == 0)
          ? tpl.substring(start + 2, j - 2).trim()
          : tpl.substring(start + 2).trim();
      out.write(_templateExpr(expr, result, extra));
      i = j;
    }
    return out.toString();
  }

  static dynamic _maybeDecodeJson(dynamic value) {
    if (value is String) {
      final t = value.trim();
      if (t.startsWith('{') || t.startsWith('[')) {
        try {
          return jsonDecode(t);
        } catch (_) {}
      }
    }
    return value;
  }

  String _templateExpr(
    String expr,
    dynamic result,
    Map<String, dynamic>? extra,
  ) {
    if (expr.isEmpty) return '';
    // `{{@@rule}}` embeds a full rule; @css:/@xpath:/@json: and
    // Default-rule prefixes evaluate as rules too.
    String? rule;
    if (expr.startsWith('@@')) {
      rule = expr.substring(2).trim();
    } else if (LegadoRuleParser.isSelectorRule(expr) ||
        expr.toLowerCase().startsWith('@json:')) {
      rule = expr;
    }
    if (rule != null) {
      final v = evaluate(rule, result: result, extra: extra);
      if (v is List) {
        return v.isEmpty ? '' : stringify(v.first);
      }
      return stringify(v);
    }
    if (expr.startsWith(r'$') || expr.startsWith('@')) {
      final all = jsonPathAll(_maybeDecodeJson(result), expr);
      return all.isEmpty ? '' : stringify(all.first);
    }
    try {
      final bindings = <String, dynamic>{
        'baseUrl': _currentBaseUrl,
        ...?extra,
        'result': _jsValue(result),
      };
      return stringify(js.eval(expr, bindings: bindings));
    } on NeedJsAjax {
      rethrow;
    } catch (_) {
      return '';
    }
  }

  String _applyRegex(String text, String rule) {
    final parts = rule.split('##');
    var out = text;
    for (var i = 1; i + 1 < parts.length; i += 2) {
      final pattern = parts[i];
      if (pattern.isEmpty) continue;
      final repl = parts[i + 1];
      try {
        out = out.replaceAll(
          RegExp(pattern, dotAll: true, multiLine: true),
          repl,
        );
      } catch (_) {}
    }
    return out;
  }

  /// Applies ruleContent.replaceRegex (##pattern##replacement).
  String applyReplaceRegex(String text) =>
      _applyRegex(text, source.rule('content', 'replaceRegex'));

  // ------------------------------------------------------------ JSONPath

  static List<dynamic> jsonPathAll(dynamic root, String path) {
    var p = path.trim();
    if (p.isEmpty) return <dynamic>[root];
    if (p.startsWith('@')) p = '\$${p.substring(1)}';
    if (p == r'$') return <dynamic>[root];
    if (!p.startsWith(r'$.') && !p.startsWith(r'$[') && !p.startsWith(r'$..')) {
      p = '\$.$p';
    }
    var cur = <dynamic>[root];
    var i = 1;
    while (i < p.length && cur.isNotEmpty) {
      if (p.startsWith('..', i)) {
        var j = i + 2;
        while (j < p.length && p[j] != '.' && p[j] != '[') {
          j++;
        }
        final key = p.substring(i + 2, j);
        i = j;
        final found = <dynamic>[];
        void walk(dynamic node) {
          if (node is Map) {
            if (node.containsKey(key)) found.add(node[key]);
            for (final v in node.values) {
              walk(v);
            }
          } else if (node is List) {
            for (final v in node) {
              walk(v);
            }
          }
        }

        for (final n in cur) {
          walk(n);
        }
        cur = found;
        continue;
      }
      if (p[i] == '.') {
        i++;
        var j = i;
        while (j < p.length && p[j] != '.' && p[j] != '[') {
          j++;
        }
        final key = p.substring(i, j);
        i = j;
        if (key.isEmpty) continue;
        final next = <dynamic>[];
        for (final v in cur) {
          if (v is Map && v.containsKey(key)) next.add(v[key]);
        }
        cur = next;
      } else if (p[i] == '[') {
        final close = p.indexOf(']', i);
        if (close < 0) break;
        final sel = p.substring(i + 1, close).trim();
        i = close + 1;
        final next = <dynamic>[];
        if (sel == '*') {
          for (final v in cur) {
            if (v is List) {
              next.addAll(v);
            } else if (v != null) {
              next.add(v);
            }
          }
        } else if (sel.startsWith('"') || sel.startsWith("'")) {
          final key = sel.substring(1, sel.length - 1);
          for (final v in cur) {
            if (v is Map && v.containsKey(key)) next.add(v[key]);
          }
        } else {
          final idx = int.tryParse(sel);
          if (idx != null) {
            for (final v in cur) {
              if (v is List && idx >= 0 && idx < v.length) next.add(v[idx]);
            }
          }
        }
        cur = next;
      } else {
        i++;
      }
    }
    return cur;
  }

  // ---------------------------------------------------------------- network

  Duration _requestTimeout() {
    const cap = Duration(seconds: 25);
    final deadline = _operationDeadline;
    if (deadline == null) return cap;
    final left = deadline.difference(DateTime.now());
    if (left <= Duration.zero) {
      throw SourceRuleException('书源操作超时，请稍后重试');
    }
    return left < cap ? left : cap;
  }

  /// Fetches [request] through the guarded HTTP stack, then runs
  /// loginCheckJs over the response.
  ///
  /// Page fetches ([cacheRaw]) cache the raw response before
  /// loginCheckJs so a replay does not refetch the page;
  /// loginCheckJs re-runs each replay and its getStrResponse hits
  /// the ajax cache. JS-issued ajax must NOT cache raw: the replay
  /// loop caches the post-loginCheck response under the ajax slot,
  /// and a raw cache hit would hand JS the unchecked body.
  Future<JsAjaxResponse> _fetchWithLoginCheck(
    JsAjaxRequest request, {
    bool allowErrorStatus = false,
    bool cacheRaw = false,
  }) async {
    var response = cacheRaw ? _ajaxCache.lookupOrNull(request) : null;
    if (response == null) {
      final res = await SourceHttp.request(
        request.url,
        method: request.method,
        body: request.body,
        headers: request.headers,
        charset: request.charset,
        timeout: _requestTimeout(),
        allowErrorStatus: allowErrorStatus,
        useCookieJar: source.enabledCookieJar,
      );
      response = JsAjaxResponse(
        url: res.url,
        statusCode: res.statusCode,
        body: res.body,
        headers: res.headers,
      );
      if (cacheRaw) _ajaxCache.storeFetched(request, response);
    }
    _currentBaseUrl = response.url;
    return _applyLoginCheck(request, response);
  }

  /// Runs the source's loginCheckJs over one response (Legado
  /// semantics): bindings `result` (StrResponse-like), `baseUrl`
  /// and `src`; cookie.setCookie and java.getStrResponse are
  /// available. A returned StrResponse/string replaces the
  /// response. JS errors are ignored — a broken check must not
  /// break otherwise-working pages — except [NeedJsAjax], which
  /// drives the replay loop.
  Future<JsAjaxResponse> _applyLoginCheck(
    JsAjaxRequest request,
    JsAjaxResponse response,
  ) async {
    final checkJs = source.loginCheckJs;
    if (checkJs.isEmpty || _loginCheckDepth >= 3) return response;
    _loginCheckDepth++;
    final previousRequest = js.currentRequest;
    js.currentRequest = request;
    try {
      final value = js.eval(
        checkJs,
        bindings: {
          'result': <String, dynamic>{
            'body': response.body,
            'url': response.url,
            'code': response.statusCode,
            'statusCode': response.statusCode,
            'headers': response.headers,
          },
          'baseUrl': response.url,
          'src': response.url,
        },
      );
      return loginCheckReplacement(value, response) ?? response;
    } on NeedJsAjax {
      rethrow;
    } catch (_) {
      // Broken check JS (or a missing QuickJS bridge) must never
      // break an otherwise-working page.
      return response;
    } finally {
      js.currentRequest = previousRequest;
      _loginCheckDepth--;
    }
  }

  /// Fetcher for JS-issued requests: same guarded stack, source
  /// headers already merged at parse time, error statuses return
  /// their body to JS instead of throwing.
  Future<JsAjaxResponse> _fetchAjax(JsAjaxRequest request) =>
      _fetchWithLoginCheck(request, allowErrorStatus: true);

  Future<String> _get(String url) async {
    if (url.trim().isEmpty) throw SourceRuleException('书源规则缺少网址');
    final response = await _fetchWithLoginCheck(
      JsAjaxRequest(url: url, headers: source.header, kind: 'page'),
      cacheRaw: true,
    );
    return response.body;
  }

  // ------------------------------------------------------------- operations

  /// One public source operation gets one cumulative JavaScript CPU
  /// budget, shared by every per-item/per-chapter/fallback eval it
  /// performs and across ajax replays. The outermost operation
  /// also owns the replay loop: when JS issues java.ajax (or
  /// loginCheckJs re-requests via getStrResponse), the request is
  /// fetched asynchronously and the operation re-runs with the
  /// response cached. Total wall time is bounded by the source's
  /// respondTime when set (clamped), else 90 seconds.
  Future<T> _withBudget<T>(Future<T> Function() action) async {
    final js = this.js;
    if (_operationDepth > 0) {
      js.beginOperation();
      try {
        return await action();
      } finally {
        js.endOperation();
      }
    }
    _operationDepth++;
    _ajaxCache.clear();
    _verificationCache.clear();
    final respondMs = source.respondTimeMs;
    final wallMs = respondMs > 0 ? respondMs.clamp(30000, 180000) : 90000;
    _operationDeadline = DateTime.now().add(Duration(milliseconds: wallMs));
    js.beginOperation();
    try {
      return await runWithAjaxReplay<T>(
        action,
        cache: _ajaxCache,
        fetcher: _fetchAjax,
        deadline: _operationDeadline,
        limitMessage: () => '书源 JS 请求次数过多或操作超时，请稍后重试',
        verificationCache: _verificationCache,
        verificationHandler: (request) => promptSourceVerification(
          request,
          sourceName: source.bookSourceName,
          headers: source.header,
          useCookieJar: source.enabledCookieJar,
        ),
      );
    } on StateError catch (e) {
      throw SourceRuleException(e.message);
    } finally {
      js.endOperation();
      _operationDeadline = null;
      _operationDepth--;
    }
  }

  /// Runs a loginUi button action the Legado way: the saved
  /// login info is stored first, then the source's loginUrl
  /// script (function definitions) plus the button's action
  /// expression execute with jsLib, java.ajax, cookie and
  /// source.getLoginInfoMap available. Returns toast messages
  /// the script reported (java.longToast), newest last.
  Future<List<String>> runLoginAction(
    String action, {
    Map<String, String> loginInfo = const <String, String>{},
  }) {
    return _withBudget(() async {
      _writeLoginInfo?.call(jsonEncode(loginInfo));
      js.toastMessages.clear();
      final script = source.loginUrl.trim();
      final body = StringBuffer();
      if (source.loginUrlIsScript) {
        body.writeln(script.startsWith('@js:') ? script.substring(4) : script);
      }
      final act = action.trim();
      if (act.isNotEmpty) {
        body.writeln(act.endsWith(';') ? act : '$act;');
      } else if (source.loginUrlIsScript) {
        // Confirm-button semantics: run login() when defined.
        body.writeln("if (typeof login === 'function') login();");
      }
      if (body.toString().trim().isEmpty) {
        throw SourceRuleException('该书源没有可执行的登录脚本');
      }
      js.eval(body.toString(), bindings: {'baseUrl': source.bookSourceUrl});
      return List<String>.of(js.toastMessages);
    });
  }

  Future<List<SourceBookItem>> search(String keyword, {int page = 1}) {
    return _withBudget(() async {
      if (source.searchUrl.trim().isEmpty) {
        throw SourceRuleException('这个书源没有配置搜索规则');
      }
      final rawUrl = evalString(
        source.searchUrl,
        extra: {'key': keyword, 'page': page},
      );
      if (rawUrl.isEmpty) throw SourceRuleException('搜索链接生成失败');
      final body = await _get(resolveUrl(rawUrl));
      return _parseBookList('search', body);
    });
  }

  List<SourceBookItem> _parseBookList(String group, String body) {
    final listRule = source.rule(group, 'bookList');
    if (listRule.trim().isEmpty) return const <SourceBookItem>[];
    final list = evalList(listRule, result: body);
    final out = <SourceBookItem>[];
    for (final raw in list) {
      // JSON items are maps; HTML selector items are elements;
      // regex list items are strings re-matched by field rules.
      final dynamic item = raw is Map ? Map<String, dynamic>.from(raw) : raw;
      String f(String name) =>
          evalString(source.rule(group, name), result: item);
      final title = f('name');
      if (title.isEmpty) continue;
      final bookUrl = resolveUrl(f('bookUrl'));
      if (bookUrl.isEmpty) continue;
      out.add(
        SourceBookItem(
          sourceUrl: source.bookSourceUrl,
          title: title,
          author: f('author'),
          coverUrl: resolveUrl(f('coverUrl')),
          intro: f('intro'),
          kind: f('kind'),
          lastChapter: f('lastChapter'),
          wordCount: f('wordCount'),
          bookUrl: bookUrl,
        ),
      );
    }
    return out;
  }

  Future<List<SourceCategory>> exploreCategories() {
    return _withBudget(() async {
      final rule = source.exploreUrl;
      if (rule.trim().isEmpty) return const <SourceCategory>[];
      dynamic value = evaluate(rule);
      if (value is String) {
        final t = value.trim();
        if (t.startsWith('[')) {
          try {
            value = jsonDecode(t);
          } catch (_) {}
        }
      }
      if (value is String) {
        // Plain-text exploreUrl (no JS): one `title::url` kind
        // per line, the original Legado format. No selects, so
        // these render as the plain category rail.
        final out = <SourceCategory>[];
        for (final line in value.split('\n')) {
          final t = line.trim();
          final sep = t.indexOf('::');
          if (sep <= 0) continue;
          final title = t.substring(0, sep).trim();
          final url = t.substring(sep + 2).trim();
          if (title.isEmpty || url.isEmpty) continue;
          out.add(SourceCategory(title: title, url: url));
        }
        return out;
      }
      if (value is! List) return const <SourceCategory>[];
      final out = <SourceCategory>[];
      for (final raw in value) {
        if (raw is! Map) continue;
        final m = Map<String, dynamic>.from(raw);
        final title = (m['title'] ?? '').toString().trim();
        if (title.isEmpty) continue;
        var chars = <String>[];
        final rawChars = m['chars'];
        if (rawChars is List) {
          chars = rawChars.map((e) => e.toString().trim()).toList();
        } else if (rawChars is String && rawChars.trim().isNotEmpty) {
          chars = rawChars
              .split(RegExp(r'[\n,，]'))
              .map((e) => e.trim())
              .toList();
        }
        // Source order is the hierarchy; drop blanks/dupes so
        // pill keys and the selected value stay unambiguous.
        final seen = <String>{};
        chars = chars
            .where((e) => e.isNotEmpty && seen.add(e))
            .toList(growable: false);
        // Optional FlexChildStyle weight from the source file;
        // values may arrive as numbers or numeric strings.
        double? styleNum(String key) {
          final style = m['style'];
          if (style is! Map) return null;
          final v = style[key];
          if (v is num) return v.toDouble();
          return double.tryParse((v ?? '').toString());
        }

        final style = m['style'];
        out.add(
          SourceCategory(
            title: title,
            url: (m['url'] ?? '').toString(),
            type: (m['type'] ?? '').toString(),
            chars: chars,
            defaultValue: (m['default'] ?? '').toString(),
            action: (m['action'] ?? '').toString(),
            flexGrow: styleNum('layout_flexGrow'),
            flexBasisPercent: styleNum('layout_flexBasisPercent'),
            wrapBefore:
                style is Map &&
                (style['layout_wrapBefore'] == true ||
                    style['layout_wrapBefore']?.toString() == 'true'),
          ),
        );
      }
      return out;
    });
  }

  /// Runs a select category action (e.g. 男频/女频) then returns the
  /// refreshed category list. Legado hands the action an
  /// `infoMap` of every select level's current value (keyed by
  /// kind title), so dependent levels can read their parents;
  /// [selectedValues] carries the UI's full selection state.
  Future<List<SourceCategory>> selectCategory(
    SourceCategory category,
    String value, {
    Map<String, String> selectedValues = const <String, String>{},
  }) {
    return _withBudget(() async {
      if (category.action.trim().isNotEmpty) {
        js.refreshExploreRequested = false;
        js.eval(
          category.action,
          bindings: {
            'infoMap': <String, dynamic>{
              ...selectedValues,
              category.title: value,
            },
          },
        );
      }
      return exploreCategories();
    });
  }

  Future<List<SourceBookItem>> exploreList(
    SourceCategory category,
    int page, {
    String key = '',
  }) {
    return _withBudget(() async {
      if (category.url.trim().isEmpty) return const <SourceBookItem>[];
      var raw = category.url.trim();
      if (raw.contains('{{') ||
          raw.startsWith('@js:') ||
          raw.startsWith('<js>')) {
        // Kind urls may be templates or JS returning the url
        // (select values are usually already baked in by the
        // regenerated exploreKinds).
        raw = stringify(evaluate(raw, extra: {'page': page, 'key': key}))
            .trim();
      }
      final url = resolveUrl(raw);
      if (url.isEmpty) return const <SourceBookItem>[];
      final body = await _get(url);
      return _parseBookList('explore', body);
    });
  }

  Future<SourceBookInfo> bookInfo(String bookUrl) {
    return _withBudget(() async {
      final body = await _get(bookUrl);
      dynamic data = body;
      final initRule = source.rule('bookInfo', 'init');
      if (initRule.trim().isNotEmpty) {
        final v = evaluate(initRule, result: body);
        if (v is String) {
          final t = v.trim();
          if (t.startsWith('{') || t.startsWith('[')) {
            try {
              data = jsonDecode(t);
            } catch (_) {
              data = v;
            }
          } else if (t.isNotEmpty) {
            data = v;
          }
        } else if (v is List) {
          // init selector narrowing the page to one element.
          if (v.isNotEmpty) data = v.first;
        } else if (v != null) {
          data = v;
        }
      }
      String f(String name) =>
          evalString(source.rule('bookInfo', name), result: data);
      final tocRaw = f('tocUrl');
      return SourceBookInfo(
        bookUrl: bookUrl,
        tocUrl: resolveUrl(tocRaw.isEmpty ? bookUrl : tocRaw),
        name: f('name'),
        author: f('author'),
        coverUrl: resolveUrl(f('coverUrl')),
        intro: f('intro'),
        kind: f('kind'),
        lastChapter: f('lastChapter'),
        wordCount: f('wordCount'),
      );
    });
  }

  Future<List<SourceChapterItem>> chapters(SourceBookInfo info) {
    return _withBudget(() async {
      final body = await _get(info.tocUrl);
      final list = evalList(
        source.rule('toc', 'chapterList'),
        result: body,
        extra: {
          'book': <String, dynamic>{
            'tocUrl': info.tocUrl,
            'bookUrl': info.bookUrl,
          },
        },
      );
      final out = <SourceChapterItem>[];
      for (final raw in list) {
        final dynamic item = raw is Map ? Map<String, dynamic>.from(raw) : raw;
        final title = evalString(
          source.rule('toc', 'chapterName'),
          result: item,
        );
        final rawUrl = evalString(
          source.rule('toc', 'chapterUrl'),
          result: item,
          extra: {
            'book': <String, dynamic>{
              'tocUrl': info.tocUrl,
              'bookUrl': info.bookUrl,
            },
          },
        );
        if (rawUrl.isEmpty) continue;
        final spec = parseUrlSpec(rawUrl);
        if (spec.url.isEmpty) continue;
        final updateRule = source.rule('toc', 'updateTime');
        var updateTime = '';
        if (updateRule.trim().isNotEmpty) {
          updateTime = evalString(updateRule, result: item);
        }
        out.add(
          SourceChapterItem(
            title: title.isEmpty ? '第 ${out.length + 1} 章' : title,
            locator: spec.encode(),
            updateTime: updateTime,
          ),
        );
      }
      return out;
    });
  }

  /// Fetches + decrypts one chapter body (HTML text, before block parsing).
  Future<String> chapterContent(String locator) {
    return _withBudget(() async {
      final spec = parseUrlSpec(locator);
      if (spec.url.isEmpty) throw SourceRuleException('章节地址为空');
      final headers = <String, String>{...source.header, ...spec.headers};
      final res = await _fetchWithLoginCheck(
        JsAjaxRequest(
          url: spec.url,
          method: spec.method,
          body: spec.body,
          headers: headers,
          charset: spec.charset,
          kind: 'page',
        ),
        cacheRaw: true,
      );
      final rule = source.rule('content', 'content');
      String html;
      if (rule.contains('hexToStr')) {
        // 有的源（如连尚读书）正文接口把「hex 文本」换成了同字节的 base64 文本，
        // 规则里的 hexToStr 仍按旧约定解码，于是整条规则空转。先用原样正文试一次，
        // 空或失败再把响应字节 hex 化后重试，规则本身不用改。
        try {
          html = evalString(rule, result: res.body);
        } on LegadoJsException {
          html = '';
        }
        if (html.trim().isEmpty) {
          try {
            html = evalString(rule, result: _hexOfUtf8(res.body));
          } on LegadoJsException catch (e) {
            if (e.message.contains('RSA ')) {
              throw SourceRuleException('这一章需要登录或购买后才能阅读，暂时无法获取正文');
            }
            rethrow;
          }
        }
      } else {
        html = evalString(rule, result: res.body);
      }
      final text = applyReplaceRegex(html);
      if (text.trim().isEmpty) {
        throw SourceRuleException('这个书源没有返回正文，可能需要登录或购买该章节');
      }
      return text;
    });
  }
}

String _hexOfUtf8(String body) {
  final buf = StringBuffer();
  for (final b in utf8.encode(body)) {
    buf.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return buf.toString();
}
