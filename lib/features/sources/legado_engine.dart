import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../core/reader_settings.dart' show ChineseConversion;
import '../reader/chinese_conversion.dart';
import 'book_source.dart';
import 'explore_url_parser.dart';
import 'legado_chapter_images.dart';
import 'legado_js.dart';
import 'legado_js_bridge.dart';
import 'legado_rule_parser.dart';
import 'legado_url_spec.dart';

export 'legado_rule_parser.dart' show RuleElement;
export 'legado_url_spec.dart' show SourceUrlSpec;
import 'source_debug.dart';
import 'source_http.dart';
import 'source_rate_limit.dart';
import 'source_verification.dart';
import 'source_webview.dart';

/// A source rule or network step failed in a way worth showing to the user.
class SourceRuleException implements Exception {
  SourceRuleException(this.message);
  final String message;
  @override
  String toString() => message;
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
  bool get isButton => type == 'button';
  bool get isText => type == 'text';

  /// A tappable book-list category: not a select/button/text control
  /// and carrying a URL. Text entries (keyword inputs) have no URL;
  /// treating one as the active category loads an empty list.
  bool get isCategory =>
      !isSelect && !isButton && !isText && url.trim().isNotEmpty;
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
    this.downloadUrls = const <String>[],
    this.canReName = true,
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

  /// `ruleBookInfo.downloadUrls`: direct download links (file/cloud
  /// sources). Shown on the detail page for copy/open; Moli does
  /// not auto-download book files from them.
  final List<String> downloadUrls;

  /// `ruleBookInfo.canReName`: false forbids renaming this book.
  /// Absent rule defaults to true (rename allowed), as in Legado.
  final bool canReName;
}

/// One TOC row. Title/volume are known up front (the list can
/// render immediately); locator/updateTime/isVip/isPay may be
/// lazy: declarative field rules are only evaluated on first
/// access and then cached, so a 1500-chapter TOC does not pay
/// 1500 chapterUrl evaluations before first paint. JS field
/// rules are evaluated eagerly by the engine (they may depend
/// on operation state), so a lazy resolver is pure rule eval.
class SourceChapterItem {
  SourceChapterItem({
    required this.title,
    required String locator,
    String updateTime = '',
    this.isVolume = false,
    bool isVip = false,
    bool isPay = false,
  }) : _locator = locator,
       _updateTime = updateTime,
       _isVip = isVip,
       _isPay = isPay,
       _resolveLocator = null,
       _resolveUpdateTime = null,
       _resolveIsVip = null,
       _resolveIsPay = null;

  SourceChapterItem.lazy({
    required this.title,
    required String Function() resolveLocator,
    String Function()? resolveUpdateTime,
    this.isVolume = false,
    bool Function()? resolveIsVip,
    bool Function()? resolveIsPay,
  }) : _locator = null,
       _updateTime = null,
       _isVip = null,
       _isPay = null,
       _resolveLocator = resolveLocator,
       _resolveUpdateTime = resolveUpdateTime,
       _resolveIsVip = resolveIsVip,
       _resolveIsPay = resolveIsPay;

  final String title;

  /// `toc.isVolume` rule: a volume heading row, not a readable chapter
  /// (Legado BookChapter.isVolume).
  final bool isVolume;

  String? _locator;
  String? _updateTime;
  bool? _isVip;
  bool? _isPay;
  final String Function()? _resolveLocator;
  final String Function()? _resolveUpdateTime;
  final bool Function()? _resolveIsVip;
  final bool Function()? _resolveIsPay;

  String get locator => _locator ??= _resolveLocator?.call() ?? '';
  String get updateTime => _updateTime ??= _resolveUpdateTime?.call() ?? '';

  /// `toc.isVip` / `toc.isPay` rules: paid chapter / already bought.
  bool get isVip => _isVip ??= _resolveIsVip?.call() ?? false;
  bool get isPay => _isPay ??= _resolveIsPay?.call() ?? false;

  /// Whether the locator has been resolved yet (diagnostics/tests).
  bool get locatorResolved => _locator != null;

  SourceChapterItem copyWith({String? title}) {
    if (_resolveLocator == null) {
      return SourceChapterItem(
        title: title ?? this.title,
        locator: locator,
        updateTime: updateTime,
        isVolume: isVolume,
        isVip: isVip,
        isPay: isPay,
      );
    }
    return SourceChapterItem.lazy(
      title: title ?? this.title,
      resolveLocator: () => locator,
      resolveUpdateTime: () => updateTime,
      isVolume: isVolume,
      resolveIsVip: () => isVip,
      resolveIsPay: () => isPay,
    );
  }
}

/// Legado String?.isTrue(): blank / "null" / false-like values are false.
bool _legadoRuleIsTrue(String value) {
  final v = value.trim();
  if (v.isEmpty || v.toLowerCase() == 'null') return false;
  return !RegExp(
    r'^(?:false|no|not|0|0\.0)$',
    caseSensitive: false,
  ).hasMatch(v);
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
    this.readLoginHeader,
    this.writeLoginHeader,
    this.readSourceValue,
    this.writeSourceValue,
    this.androidId,
    this.cacheDirectoryProvider,
    this.browserHandler,
    this.webViewHandler,
    this.inlineChapterImages = true,
  }) : _readVariable = readVariable ?? (() => null),
       _writeVariable = writeVariable ?? ((_) {}),
       _readLoginInfo = readLoginInfo,
       _writeLoginInfo = writeLoginInfo;

  final BookSource source;
  final String? Function() _readVariable;
  final void Function(String value) _writeVariable;
  final String? Function()? _readLoginInfo;
  final void Function(String value)? _writeLoginInfo;
  final String? Function()? readLoginHeader;
  final void Function(String value)? writeLoginHeader;

  /// Per-source key/value store behind `source.get` / `source.put`.
  final String Function(String key)? readSourceValue;
  final void Function(String key, String value)? writeSourceValue;

  /// Device identifier for `java.androidId()`.
  final String Function()? androidId;

  /// App-private directory for `cache.putFile`/`getFile`.
  final String? Function()? cacheDirectoryProvider;

  /// Test/caller seam for `java.startBrowser[Await]`; defaults to the
  /// built-in web login browser.
  final JsBrowserHandler? browserHandler;

  /// Test/caller seam for the `webView` URL option and
  /// `java.webView`/`webViewGetSource`; defaults to the overlay
  /// WebView loader in source_webview.dart.
  final JsWebViewHandler? webViewHandler;

  /// Decode chapter illustrations into data URIs so the existing offline HTML
  /// importer stores them as reader assets. Can be turned off by callers that
  /// only need raw chapter markup.
  final bool inlineChapterImages;

  LegadoJs? _js;

  /// Runtime `concurrentRate` override from
  /// `source.setConcurrentRate(...)`; null = use the declared rate.
  ConcurrentRate? _rateOverride;
  bool _rateOverridden = false;

  ConcurrentRate? get _effectiveRate =>
      _rateOverridden ? _rateOverride : source.rateLimit;

  /// Replay cache for JS-issued HTTP and this operation's page
  /// fetches; cleared at the start of every public operation.
  final JsAjaxCache _ajaxCache = JsAjaxCache();

  /// Captcha answers for this operation (java.getVerificationCode).
  final JsVerificationCache _verificationCache = JsVerificationCache();

  /// Browser pages completed for this operation (java.startBrowserAwait).
  final JsBrowserCache _browserCache = JsBrowserCache();

  /// WebView pages loaded for this operation (java.webView family).
  final JsWebViewCache _webViewCache = JsWebViewCache();

  /// Source headers resolved for the current operation. Dynamic `header`
  /// rules (`@js:` / `<js>`) are evaluated once per operation so every page,
  /// JS ajax and image request sees the same base headers.
  bool _sourceHeaderResolved = false;
  Map<String, String> _resolvedSourceHeader = const <String, String>{};

  /// Rule variables written by `@put:{...}` and read by `@get:key`.
  /// Legado keeps these in the chapter/book/ruleData/source scope chain;
  /// the engine is cached per source, so an in-memory map preserves values
  /// across fields and operations without overwriting the JS source variable.
  final Map<String, String> _ruleVariables = <String, String>{};
  int _loginCheckDepth = 0;
  DateTime? _operationDeadline;

  /// Content/baseUrl set by `java.setContent` inside a JS snippet;
  /// `java.getString` without explicit content falls back to it.
  /// Cleared at every outermost JS evaluation and operation.
  dynamic _jsContent;
  String? _jsContentBaseUrl;

  /// Last page URL fetched, for resolving relative ajax URLs.
  String _currentBaseUrl = '';

  /// Rule `baseUrl` binding. Legado passes the full page/chapter address
  /// (including a `,{options}` suffix) so rules such as
  /// `JSON.parse(baseUrl.slice(baseUrl.indexOf('{')))` can read request
  /// metadata authored by the source.
  String _currentRuleBaseUrl = '';

  String get _ruleBaseUrl =>
      _currentRuleBaseUrl.isNotEmpty ? _currentRuleBaseUrl : _currentBaseUrl;

  LegadoJs get js => _js ??= LegadoJs(
    jsLib: source.jsLib,
    sourceKey: source.key,
    readVariable: _readVariable,
    writeVariable: _writeVariable,
    ajaxCache: _ajaxCache,
    verificationCache: _verificationCache,
    resolveAjaxUrl: _resolveAjaxUrl,
    ajaxBaseHeaders: source.header,
    ajaxBaseHeadersProvider: _effectiveBaseHeaders,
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
    readLoginHeader: readLoginHeader,
    writeLoginHeader: writeLoginHeader,
    browserCache: _browserCache,
    webViewCache: _webViewCache,
    webViewUseCookieJar: source.enabledCookieJar,
    readSourceValue: readSourceValue,
    writeSourceValue: writeSourceValue,
    androidId: androidId,
    respondTimeMs: source.respondTimeMs,
    ruleGetString: _jsGetString,
    ruleGetStringList: _jsGetStringList,
    ruleGetElements: _jsGetElements,
    ruleSetContent: _jsSetContent,
    chineseConvert: (text, traditionalToSimplified) => convertChineseText(
      text,
      traditionalToSimplified
          ? ChineseConversion.traditionalToSimplified
          : ChineseConversion.simplifiedToTraditional,
    ),
    ruleVariables: _ruleVariables,
    cookieReplace: (url, cookie) {
      if (!source.enabledCookieJar) return;
      final uri = Uri.tryParse(resolveUrl(url));
      if (uri == null) return;
      SourceHttp.cookieJar.removeFor(uri);
      if (cookie.trim().isNotEmpty) {
        SourceHttp.cookieJar.storeFromJs(uri, cookie);
      }
    },
    cacheDirectoryProvider: cacheDirectoryProvider,
    onDebugLog: (message) => _debug('java.log', message),
    concurrentRate: source.concurrentRate,
    onConcurrentRateChanged: (rate) {
      _rateOverridden = true;
      _rateOverride = ConcurrentRate.parse(rate);
    },
    // Read-only entity fields for `source.*` JS properties
    // (Legado Max BaseSource). Scalars verbatim; rule objects as
    // JSON text, matching how sources read them back.
    sourceFields: <String, dynamic>{
      for (final key in const <String>[
        'bookSourceUrl',
        'bookSourceName',
        'bookSourceGroup',
        'bookSourceType',
        'searchUrl',
        'exploreUrl',
        'loginUrl',
        'loginUi',
        'header',
        'jsLib',
        'concurrentRate',
        'enabledCookieJar',
        'loginCheckJs',
        'respondTime',
        'weight',
        'mainJs',
        'enabled',
        'enabledExplore',
        'customOrder',
        'bookUrlPattern',
        'coverDecodeJs',
        'eventListener',
        'customButton',
      ])
        if (source.raw[key] != null)
          key:
              source.raw[key] is String ||
                  source.raw[key] is num ||
                  source.raw[key] is bool
              ? source.raw[key]
              : jsonEncode(source.raw[key]),
      for (final key in const <String>[
        'ruleSearch',
        'ruleExplore',
        'ruleBookInfo',
        'ruleToc',
        'ruleContent',
      ])
        if (source.raw[key] != null) key: jsonEncode(source.raw[key]),
    },
  );

  /// 规则逐步输出（批次5）：每步的输入摘要与结果计数进调试日志，
  /// 校验页/调试页可见。只记摘要，不记整页 HTML/Cookie/正文全文。
  void _debug(String stage, String message, {bool error = false}) {
    SourceDebugLog.instance.add(
      sourceKey: source.key,
      sourceName: source.bookSourceName,
      stage: stage,
      message: message,
      level: error ? SourceDebugLevel.error : SourceDebugLevel.info,
    );
  }

  static String _preview(String text, [int max = 60]) {
    final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return clean.length > max ? '${clean.substring(0, max)}…' : clean;
  }

  /// One-line response diagnosis for the debug log: HTTP status,
  /// body size, JSON `code`/`message` when present (else a short
  /// preview), and the request header *names* that went out.
  /// Header values are never logged (tokens/cookies stay secret).
  /// Every empty/failed stage logs this so a failure is locatable
  /// from the log alone (user requirement: explicit error codes).
  static String _responseDiagnosis(
    String body, {
    int? statusCode,
    Map<String, String> requestHeaders = const <String, String>{},
  }) {
    final parts = <String>[
      if (statusCode != null) 'HTTP $statusCode',
      '响应 ${body.length} 字符',
    ];
    final trimmed = body.trimLeft();
    var codeLogged = false;
    if (trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(body);
        if (decoded is Map &&
            (decoded.containsKey('code') || decoded.containsKey('message'))) {
          parts.add(
            '响应 code=${decoded['code']} '
            'message=${_preview('${decoded['message'] ?? ''}')}',
          );
          codeLogged = true;
        }
      } catch (_) {}
    }
    if (!codeLogged && trimmed.isNotEmpty) {
      parts.add('响应预览「${_preview(trimmed)}」');
    }
    if (trimmed.isEmpty) parts.add('响应体为空');
    if (requestHeaders.isNotEmpty) {
      final names = requestHeaders.keys.toList()..sort();
      parts.add('请求头 ${names.join('/')}');
      for (final entry in requestHeaders.entries) {
        if (entry.key.toLowerCase() == 'x-khronos') {
          final khronos = int.tryParse(entry.value.trim());
          if (khronos != null) {
            final skew =
                khronos - DateTime.now().millisecondsSinceEpoch ~/ 1000;
            parts.add('X-Khronos 时差 ${skew}s');
          }
        }
      }
    }
    return parts.join('，');
  }

  // ------------------------------------------- java.getString family

  dynamic _jsRuleContent(dynamic content) => content ?? _jsContent;

  /// `java.getString(rule, content, isUrl)`: the complete rule
  /// pipeline (selector/XPath/JSONPath/regex/template/connectors/
  /// `##` replace/JS), not just JSONPath.
  String _jsGetString(String rule, dynamic content, bool isUrl) {
    final value = evalString(rule, result: _jsRuleContent(content));
    if (!isUrl || value.isEmpty) return value;
    // Legado's AnalyzeRule baseUrl defaults to the source URL when no
    // page has been fetched yet, so isUrl still absolutizes.
    final base = (_jsContentBaseUrl?.trim().isNotEmpty ?? false)
        ? _jsContentBaseUrl!
        : _ruleBaseUrl.isNotEmpty
        ? _ruleBaseUrl
        : source.bookSourceUrl;
    return _resolvePageUrl(value, base);
  }

  /// `java.getStringList(rule, content)`.
  List<String> _jsGetStringList(String rule, dynamic content) {
    final items = evalList(rule, result: _jsRuleContent(content));
    return [
      for (final item in items)
        item is RuleElement ? item.text : stringify(item),
    ];
  }

  /// `java.getElements(rule, content)` / `java.getElement`: HTML
  /// elements travel as `{__moliElement, html, text}` for the JS
  /// element facade; JSON hits travel as their raw values.
  List<dynamic> _jsGetElements(String rule, dynamic content) {
    final items = evalList(rule, result: _jsRuleContent(content));
    return [
      for (final item in items)
        if (item is RuleElement)
          <String, dynamic>{
            '__moliElement': true,
            'html': item.outerHtml,
            'text': item.text,
          }
        else
          item,
    ];
  }

  /// `java.setContent(content, baseUrl)`; a null content clears.
  void _jsSetContent(dynamic content, String? baseUrl) {
    _jsContent = content;
    if (baseUrl != null && baseUrl.trim().isNotEmpty) {
      _jsContentBaseUrl = baseUrl.trim();
      _currentBaseUrl = baseUrl.trim();
    } else if (content == null) {
      _jsContentBaseUrl = null;
    }
  }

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

  String resolveUrl(String raw, {String? baseUrl}) =>
      resolveLegadoUrl(raw, baseUrl ?? source.bookSourceUrl);

  /// Resolves a rule value relative to an actual fetched page URL.
  ///
  /// Source-level URLs intentionally use [resolveLegadoUrl], which treats a
  /// bare origin pasted as a source URL as a directory. A successfully fetched
  /// page is different: `/detail/7` is a file, so `../toc/7` must resolve to
  /// `/toc/7`. Appending a slash before resolving would incorrectly produce
  /// `/detail/toc/7`.
  String _resolvePageUrl(String raw, String baseUrl) {
    final value = raw.trim();
    if (value.isEmpty) return value;
    final lower = value.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return value;
    }
    final base = Uri.tryParse(baseUrl.trim());
    if (base != null && base.hasScheme && base.host.isNotEmpty) {
      try {
        final resolved = base.resolve(value);
        if ((resolved.scheme == 'http' || resolved.scheme == 'https') &&
            resolved.host.isNotEmpty) {
          return resolved.toString();
        }
      } catch (_) {}
    }
    return resolveLegadoUrl(value, baseUrl);
  }

  /// Splits a Legado URL (url,{json options}) into a request spec.
  SourceUrlSpec parseUrlSpec(String raw, {String? baseUrl}) =>
      parseLegadoUrlSpec(raw, baseUrl: baseUrl ?? source.bookSourceUrl);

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

  /// Evaluates a rule: connectors (`&&`/`||`/`%%`), JS (`@js:`/`<js>`,
  /// also chained after a selector rule), templates, JSONPath,
  /// Default/CSS/XPath/regex selector rules, `##` replace suffix, or a
  /// literal. Selector rules return every match as a list.
  dynamic evaluate(
    String rawRule, {
    dynamic result,
    Map<String, dynamic>? extra,
  }) {
    var text = rawRule.trim();
    if (text.isEmpty) return null;

    // Whole-rule JS.
    if (text.startsWith('@js:')) {
      final bindings = <String, dynamic>{
        'baseUrl': _ruleBaseUrl,
        'src': _jsValue(result),
        ...?extra,
        'result': _jsValue(result ?? extra?['result']),
      };
      return js.eval(text.substring(4).trim(), bindings: bindings);
    }
    if (text.startsWith('<js>')) {
      final end = text.indexOf('</js>');
      if (end >= 0) {
        final bindings = <String, dynamic>{
          'baseUrl': _ruleBaseUrl,
          ...?extra,
          'result': _jsValue(result ?? extra?['result']),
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
        'baseUrl': _ruleBaseUrl,
        'src': _jsValue(result),
        ...?extra,
        'result': _jsValue(left ?? extra?['result']),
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
          'baseUrl': _ruleBaseUrl,
          ...?extra,
          'result': _jsValue(left ?? extra?['result']),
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

    // Connectors. Pure-regex rules keep their pattern (including its
    // `&&`-chained stages) intact.
    if (_regexSpec(text) == null) {
      final split = LegadoRuleParser.splitConnectors(text);
      if (split != null) {
        final (op, parts) = split;
        // `||` is a fallback chain: do not evaluate a later branch (which may
        // be a JS/network rule) when an earlier branch already has a value.
        if (op == '||') {
          for (final part in parts) {
            final value = evaluate(part, result: result, extra: extra);
            if (!LegadoRuleParser.connectorValueIsEmpty(value)) return value;
          }
          return null;
        }
        final values = [
          for (final part in parts)
            evaluate(part, result: result, extra: extra),
        ];
        // `&&` keeps one value per line and `%%` interleaves by the first
        // list; both must preserve every match rather than concatenating
        // adjacent fields into a single unreadable string.
        return LegadoRuleParser.combineConnectors(op, values);
      }
    }

    // `@put:{...}` / `@get:key` rule variables (Legado RuleAnalyzer).
    if (text.contains('@put:') || text.contains('@get:')) {
      final resolved = _applyRuleVariables(text, result: result, extra: extra);
      if (resolved.direct != null) return resolved.direct;
      text = resolved.text;
      if (text.isEmpty) return null;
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

    if (_hasTemplate(text)) {
      return _evaluateTemplate(text, result, extra);
    }
    final regex = _regexSpec(text);
    if (regex != null) return _regexValues(regex, result);
    final lower = text.toLowerCase();
    final mode = LegadoRuleParser.detectRuleMode(text, content: result);
    switch (mode) {
      case LegadoRuleMode.jsonPath:
        final path = lower.startsWith('@json:')
            ? text.substring(6).trim()
            : text;
        final all = LegadoRuleParser.jsonPathAll(
          _maybeDecodeJson(result),
          path,
        );
        // A JSONPath getString joins every hit with '\n' (AnalyzeByJSonPath);
        // returning the whole list lets evalString do that while evalList
        // already receives the same items.
        if (all.isNotEmpty) return all;
        // With JSON content the helper auto-detects JSONPath even for a
        // plain rule. Preserve the engine's legacy fallback when that
        // implicit path selects nothing: JS/HTML selectors still evaluate
        // normally, and an unrecognised plain string is a literal.
        // Explicit JSONPath forms keep their null/empty missing semantics.
        if (lower.startsWith('@json:') ||
            text.startsWith(r'$') ||
            text.startsWith('@')) {
          return null;
        }
        if (LegadoRuleParser.isSelectorRule(text)) {
          return LegadoRuleParser.evaluateAll(text, result);
        }
        // JSON content turns every default-mode rule into a JSONPath
        // lookup (AnalyzeRule: `isJSON -> Mode.Json`), so a plain field
        // name with no matching key is empty — not the literal field
        // name (`voltype` on a chapter row must not read as "true").
        // Non-path prose keeps its legacy literal fallback.
        if (LegadoRuleParser.isJsonContent(result) &&
            _plainFieldPath.hasMatch(text)) {
          return null;
        }
        return text;
      case LegadoRuleMode.xpath:
        // A leading-`/` string with no content to select from is a
        // relative URL literal, not an XPath: searchUrl values like
        // `/list,{"webView":true}` (no {{key}} template) must reach
        // the fetch layer intact. Real XPath rules always run
        // against page content and keep the selector path.
        if (result == null &&
            !text.startsWith('//') &&
            !text.startsWith('(/') &&
            !text.contains('@') &&
            !text.contains('[')) {
          return text;
        }
        return LegadoRuleParser.evaluateAll(text, result);
      case LegadoRuleMode.jsoup:
        // Default/Jsoup mode is only actionable for a selector or an
        // explicit `@css:` rule. A plain non-selector string is a literal
        // (e.g. a plain-text exploreUrl with no response content), as in
        // the pre-parser engine -- do not turn it into an empty selection.
        if (lower.startsWith('@css:') ||
            LegadoRuleParser.isSelectorRule(text)) {
          return LegadoRuleParser.evaluateAll(text, result);
        }
        return text;
      case LegadoRuleMode.regex:
        // Only an unprefixed `:pattern` reaches here; the capture-suffix
        // form was handled by `_regexSpec` above.
        return _regexValues((
          pattern: text.substring(1).trim(),
          index: null,
        ), result);
    }
  }

  static final RegExp _putRulePattern = RegExp(
    r'@put:(\{[^}]*\})',
    caseSensitive: false,
  );
  static final RegExp _getRulePattern = RegExp(
    r'@get:\{([^}]+)\}|@get:([^\s@#&|{}]+)',
    caseSensitive: false,
  );

  /// Applies Legado's `@put` / `@get` protocol within one rule segment.
  ///
  /// Every `@put:{key: rule}` value is itself a rule evaluated against the
  /// current `result`; it is removed from the working rule. `@get:key` (or
  /// the braced `@get:{key}` form) is replaced by the stored value before the
  /// rest of the selector/JS pipeline runs.
  ({String text, String? direct}) _applyRuleVariables(
    String rule, {
    dynamic result,
    Map<String, dynamic>? extra,
  }) {
    var text = rule;
    if (text.contains('@put:')) {
      for (final match in _putRulePattern.allMatches(rule).toList()) {
        text = text.replaceFirst(match.group(0)!, '');
        final raw = match.group(1)!;
        final put = _parsePutMap(raw);
        if (put == null) continue;
        put.forEach((key, valueRule) {
          _ruleVariables[key] = evalString(
            valueRule.toString(),
            result: result,
            extra: extra,
          );
        });
      }
    }
    text = text.trim();
    // A rule that is only `@get:key` yields the stored value verbatim. The
    // value may look like a URL or selector and must not be re-parsed as one.
    final pureGet = RegExp(
      r'^@get:\{?([^}@\s#&|{}]+)\}?$',
      caseSensitive: false,
    ).firstMatch(text);
    if (pureGet != null) {
      final key = pureGet.group(1)!.trim();
      return (text: '', direct: _ruleVariables[key] ?? '');
    }
    if (text.contains('@get:')) {
      text = text.replaceAllMapped(_getRulePattern, (match) {
        final key = (match.group(1) ?? match.group(2) ?? '').trim();
        return _ruleVariables[key] ?? '';
      });
    }
    return (text: text.trim(), direct: null);
  }

  /// Parses the `@put:{...}` body. Legado sources write both the strict
  /// JSON form (`{"bid":"$.book_id"}`) and the unquoted form
  /// (`{bid:$.book_info.book_id}`, also single-quoted or mixed, several
  /// pairs comma-separated); the value is a rule either way, so only the
  /// key/value framing is normalised here. Returns null when no pair
  /// parses, preserving the old skip-on-malformed behaviour.
  static Map<String, String>? _parsePutMap(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return {
          for (final entry in decoded.entries) '${entry.key}': '${entry.value}',
        };
      }
    } catch (_) {
      // Fall through to the unquoted form.
    }
    final body = raw.trim();
    if (!body.startsWith('{') || !body.endsWith('}')) return null;
    final inner = body.substring(1, body.length - 1).trim();
    if (inner.isEmpty) return null;
    final out = <String, String>{};
    for (final pair in _splitPutPairs(inner)) {
      final colon = _putPairColon(pair);
      if (colon <= 0) continue;
      final key = _unquotePutToken(pair.substring(0, colon).trim());
      final value = _unquotePutToken(pair.substring(colon + 1).trim());
      if (key.isEmpty || value.isEmpty) continue;
      out[key] = value;
    }
    return out.isEmpty ? null : out;
  }

  /// Splits `@put` pairs on top-level commas: commas inside quotes or
  /// `[]`/`()`/`{}` (JSONPath unions, CSS `:contains(a,b)`, …) belong
  /// to the value rule.
  static List<String> _splitPutPairs(String inner) {
    final parts = <String>[];
    var depth = 0;
    String? quote;
    var start = 0;
    for (var i = 0; i < inner.length; i++) {
      final ch = inner[i];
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
      } else if (ch == '[' || ch == '(' || ch == '{') {
        depth++;
      } else if (ch == ']' || ch == ')' || ch == '}') {
        if (depth > 0) depth--;
      } else if (ch == ',' && depth == 0) {
        parts.add(inner.substring(start, i));
        start = i + 1;
      }
    }
    parts.add(inner.substring(start));
    return parts;
  }

  /// Index of the key/value `:` in one `@put` pair: the first colon
  /// outside quotes/brackets. Later colons belong to the value rule
  /// (`@css:div`, `http://…`, XPath predicates).
  static int _putPairColon(String pair) {
    var depth = 0;
    String? quote;
    for (var i = 0; i < pair.length; i++) {
      final ch = pair[i];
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
      } else if (ch == '[' || ch == '(' || ch == '{') {
        depth++;
      } else if (ch == ']' || ch == ')' || ch == '}') {
        if (depth > 0) depth--;
      } else if (ch == ':' && depth == 0) {
        return i;
      }
    }
    return -1;
  }

  /// Strips one layer of matching single/double quotes (with backslash
  /// escapes) from an `@put` key or value token; unquoted tokens pass
  /// through unchanged.
  static String _unquotePutToken(String token) {
    if (token.length < 2) return token;
    final quote = token[0];
    if ((quote != "'" && quote != '"') || token[token.length - 1] != quote) {
      return token;
    }
    final inner = token.substring(1, token.length - 1);
    if (!inner.contains(r'\')) return inner;
    return inner.replaceAllMapped(
      RegExp(r'\\(.)', dotAll: true),
      (m) => switch (m.group(1)) {
        'n' => '\n',
        'r' => '\r',
        't' => '\t',
        final other => other!,
      },
    );
  }

  static final RegExp _trailingRegexGroup = RegExp(r'\$(\d{1,2})\s*$');

  /// Plain JSON field names / rootless dotted paths (`url`, `voltype`,
  /// `data.bookId`), as opposed to literal prose such as `未知`.
  static final RegExp _plainFieldPath = RegExp(
    r'^[A-Za-z0-9_$-]+(?:\.[A-Za-z0-9_$-]+)*$',
  );

  /// Splits the Legado regex field form into its pattern and optional `$n`
  /// capture selector. `$0` is the whole match; without a selector a field
  /// defaults to capture 1 (or the whole match when the pattern has no
  /// groups). A trailing selector is a rule-level feature rather than part of
  /// the regular expression itself.
  ({String pattern, int? index})? _regexSpec(String rawRule) {
    var text = rawRule.trim();
    final capture = _trailingRegexGroup.firstMatch(text);
    int? index;
    if (capture != null) {
      index = int.parse(capture.group(1)!);
      text = text.substring(0, capture.start).trim();
    }
    if (text.startsWith(':')) {
      text = text.substring(1).trim();
    } else if (index == null) {
      return null;
    }
    if (text.isEmpty) return null;
    return (pattern: text, index: index);
  }

  String _regexValue(List<String> match, int index) {
    if (index <= 0) return match.isEmpty ? '' : match[0];
    if (index < match.length) return match[index];
    return '';
  }

  /// `getElements`/list mode keeps all matches. Without an explicit `$n`,
  /// each list item uses the captured groups (concatenated when a pattern has
  /// several), preserving the historic Legado regex-list shape expected by
  /// bookList rules. With `$n`, every match selects that same capture.
  List<String> _regexValues(
    ({String pattern, int? index}) spec,
    dynamic result,
  ) {
    final matches = LegadoRuleParser.regexMatches(spec.pattern, result);
    final index = spec.index;
    return [
      for (final match in matches)
        if (index != null)
          _regexValue(match, index)
        else if (match.length <= 1)
          match.first
        else
          match.skip(1).join(),
    ];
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
    final text = rawRule.trim();
    final hashAt = _hashSuffixAt(text);
    final regexBase = hashAt > 0 ? text.substring(0, hashAt) : text;
    final regex = _regexSpec(regexBase);
    if (regex != null &&
        !_hasTemplate(regexBase) &&
        !regexBase.contains('@js:') &&
        !regexBase.contains('<js>')) {
      final matches = LegadoRuleParser.regexMatches(regex.pattern, result);
      if (matches.isEmpty) return '';
      final first = matches.first;
      final index = regex.index ?? (first.length > 1 ? 1 : 0);
      var out = _regexValue(first, index);
      if (hashAt > 0) out = _applyRegex(out, text.substring(hashAt));
      return out.trim();
    }
    final v = evaluate(rawRule, result: result, extra: extra);
    if (v == null) return '';
    if (v is List) {
      // AnalyzeByJSonPath.getString: every element is stringified and the
      // results are joined by newlines. Booleans/maps must not collapse the
      // whole list into one JSON array string (toc.isVolume is often a
      // JSONPath boolean rule).
      return v
          .map((e) => e is RuleElement ? e.text : stringify(e).trim())
          .where((e) => e.isNotEmpty)
          .join('\n')
          .trim();
    }
    return stringify(v).trim();
  }

  List<dynamic> evalList(
    String rawRule, {
    dynamic result,
    Map<String, dynamic>? extra,
  }) => _evalListFlagged(rawRule, result: result, extra: extra).$1;

  /// [evalList] plus whether the items came from an actual list value
  /// (vs a single Map hit wrapped as a one-item list). The `||`
  /// fallback in list context needs the distinction:
  /// `$.body||$.body.books` where body is a Map must fall through to
  /// the books array, while a one-book array is a real result.
  (List<dynamic>, bool) _evalListFlagged(
    String rawRule, {
    dynamic result,
    Map<String, dynamic>? extra,
  }) {
    final text = rawRule.trim();
    final lower = text.toLowerCase();
    final mode = LegadoRuleParser.detectRuleMode(text, content: result);
    if (_regexSpec(text) == null &&
        mode == LegadoRuleMode.jsonPath &&
        !_hasTemplate(text) &&
        !text.contains('##') &&
        !text.contains('@js:') &&
        !text.contains('<js>') &&
        LegadoRuleParser.splitConnectors(text) == null) {
      final path = lower.startsWith('@json:') ? text.substring(6).trim() : text;
      final hits = LegadoRuleParser.jsonPathAll(_maybeDecodeJson(result), path);
      if (hits.length == 1 && hits.single is List) {
        return (List<dynamic>.of(hits.single as List), true);
      }
      return (hits, hits.length != 1 || hits.single is! Map);
    }
    final split = LegadoRuleParser.splitConnectors(text);
    if (split != null && split.$1 == '||' && _regexSpec(text) == null) {
      List<dynamic>? fallback;
      for (final part in split.$2) {
        final (items, wasList) = _evalListFlagged(
          part,
          result: result,
          extra: extra,
        );
        if (items.isEmpty) continue;
        if (!wasList) {
          fallback ??= items;
          continue;
        }
        return (items, true);
      }
      return (fallback ?? const <dynamic>[], fallback != null);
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
    if (v is List) {
      if (v.length == 1 && v.single is List) {
        return (List<dynamic>.of(v.single as List), true);
      }
      return (v, true);
    }
    if (v is Map || v is RuleElement) return (<dynamic>[v], false);
    return (const <dynamic>[], false);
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

  /// `{{...}}` templates plus the single-brace JSONPath form
  /// (`{$.u}`, `{$.info.id}`) some sources use in bookUrl/chapterUrl.
  static final RegExp _singleBraceJsonPath = RegExp(r'\{(\$[.\[].*?|@\..*?)\}');

  static bool _hasTemplate(String text) =>
      text.contains('{{') || _singleBraceJsonPath.hasMatch(text);

  dynamic _evaluateTemplate(
    String tpl,
    dynamic result,
    Map<String, dynamic>? extra,
  ) {
    final out = StringBuffer();
    var i = 0;
    while (i < tpl.length) {
      final start = tpl.indexOf('{{', i);
      final single = _singleBraceJsonPath.firstMatch(tpl.substring(i));
      final singleStart = single == null ? -1 : i + single.start;
      if (singleStart >= 0 && (start < 0 || singleStart < start)) {
        out.write(tpl.substring(i, singleStart));
        out.write(_templateExpr(single!.group(1)!.trim(), result, extra));
        i = singleStart + single.group(0)!.length;
        continue;
      }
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
    if (expr.toLowerCase().startsWith('@get:')) {
      return evaluate(expr, result: result, extra: extra)?.toString() ?? '';
    }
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
        'baseUrl': _ruleBaseUrl,
        'src': _jsValue(result),
        ...?extra,
        'result': _jsValue(result ?? extra?['result']),
      };
      return stringify(js.eval(expr, bindings: bindings));
    } on NeedJsAjax {
      rethrow;
    } catch (_) {
      return '';
    }
  }

  String _applyRegex(String text, String rule) {
    // `##pattern##replacement[###]`: `$0..$n` capture references are expanded
    // in the replacement, and the trailing `###` form keeps only the first
    // match. Keeping this in the shared helper also gives malformed patterns
    // the same literal fallback as Legado.
    return LegadoRuleParser.applyReplacement(text, rule);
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

  // ------------------------------------------------------------- headers

  /// Default User-Agent used when neither the source header rule nor the
  /// stored login header supplies one (Legado AppConfig.userAgent fallback).
  static const String defaultUserAgent =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

  static void _putHeader(
    Map<String, String> headers,
    String name,
    String value,
  ) {
    final key = name.trim();
    if (key.isEmpty) return;
    final lower = key.toLowerCase();
    headers.removeWhere((existing, _) => existing.toLowerCase() == lower);
    headers[key] = value;
  }

  Map<String, String> _parseHeaderValue(dynamic value) {
    if (value is Map) {
      return <String, String>{
        for (final entry in value.entries)
          if (entry.key.toString().trim().isNotEmpty)
            entry.key.toString().trim(): '${entry.value ?? ''}',
      };
    }
    if (value is! String) return const <String, String>{};
    final text = value.trim();
    if (text.isEmpty) return const <String, String>{};
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) {
        return <String, String>{
          for (final entry in decoded.entries)
            if (entry.key.toString().trim().isNotEmpty)
              entry.key.toString().trim(): '${entry.value ?? ''}',
        };
      }
    } catch (_) {}
    return const <String, String>{};
  }

  Map<String, String> _loginHeaderMap() =>
      _parseHeaderValue(readLoginHeader?.call() ?? '');

  Future<Map<String, String>> _evaluateSourceHeaderRule() async {
    final raw = source.raw['header'];
    if (raw == null) return const <String, String>{};
    if (raw is Map) return source.header;
    final text = raw.toString().trim();
    if (text.isEmpty) return const <String, String>{};
    final lower = text.toLowerCase();
    String? expression;
    if (lower.startsWith('@js:')) {
      expression = text.substring(4).trim();
    } else if (lower.startsWith('<js>')) {
      final end = lower.lastIndexOf('</js>');
      if (end > 4) expression = text.substring(4, end).trim();
    }
    if (expression == null || expression.isEmpty) return source.header;
    try {
      final value = js.eval(
        expression,
        bindings: <String, dynamic>{'baseUrl': source.bookSourceUrl},
      );
      return _parseHeaderValue(value);
    } on NeedJsAjax {
      rethrow;
    } on NeedJsVerification {
      rethrow;
    } on NeedJsBrowser {
      rethrow;
    } catch (_) {
      // A broken header rule must not poison every request; Legado logs and
      // continues with no source headers when evaluation throws.
      return const <String, String>{};
    }
  }

  Future<void> _ensureSourceHeaders() async {
    if (_sourceHeaderResolved) return;
    _resolvedSourceHeader = await _evaluateSourceHeaderRule();
    _sourceHeaderResolved = true;
  }

  /// Source headers with the default User-Agent and stored login headers
  /// applied (Legado BaseSource.getHeaderMap(hasLoginHeader = true)).
  Map<String, String> _effectiveBaseHeaders() {
    final out = <String, String>{};
    final base = _sourceHeaderResolved ? _resolvedSourceHeader : source.header;
    base.forEach((name, value) => _putHeader(out, name, value));
    if (!out.keys.any((key) => key.toLowerCase() == 'user-agent')) {
      out['User-Agent'] = defaultUserAgent;
    }
    _loginHeaderMap().forEach((name, value) => _putHeader(out, name, value));
    return out;
  }

  /// Resolved headers for a non-rule request such as a cover download.
  Future<Map<String, String>> headersForRequest() async {
    await _ensureSourceHeaders();
    return _effectiveBaseHeaders();
  }

  // ---------------------------------------------------------------- network

  /// Per-request ceiling when the source declares no timeout.
  /// Deliberately generous (user requirement: slow sources get
  /// ample time; only a permanently hung request is cut off).
  static const Duration defaultRequestTimeout = Duration(seconds: 300);

  /// Whole-operation wall-clock budget when the source declares no
  /// `respondTime`; a declared value is honoured up to
  /// [maxOperationTimeout]. Both are anti-hang ceilings only.
  static const Duration defaultOperationTimeout = Duration(seconds: 600);
  static const Duration maxOperationTimeout = Duration(seconds: 1800);

  Duration _requestTimeout({int? explicitMs}) {
    final deadline = _operationDeadline;
    if (deadline == null) {
      return explicitMs == null
          ? defaultRequestTimeout
          : Duration(milliseconds: explicitMs);
    }
    final left = deadline.difference(DateTime.now());
    if (left <= Duration.zero) {
      throw SourceRuleException(
        '书源操作超时（已超过 ${defaultOperationTimeout.inSeconds} 秒上限，'
        '源站或脚本无响应）',
      );
    }
    // An explicit URL-option/java.ajax timeout is protocol
    // semantics: honour it as written, bounded only by the
    // remaining operation budget.
    if (explicitMs != null) {
      final explicit = Duration(milliseconds: explicitMs);
      return explicit < left ? explicit : left;
    }
    return left < defaultRequestTimeout ? left : defaultRequestTimeout;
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
    // Legado `js` URL option runs before the request (and before the
    // raw-cache lookup, so replay slot order stays stable when the
    // script itself issues java.ajax).
    final effective = request.js == null ? request : _applyUrlJs(request);
    var response = cacheRaw ? _ajaxCache.lookupOrNull(effective) : null;
    if (response == null) {
      response = await runWithSourceRetry<JsAjaxResponse>(
        (_) => _fetchRaw(effective),
        retry: effective.retry,
        isRetryableResult: (r) =>
            r.statusCode == 502 || r.statusCode == 503 || r.statusCode == 504,
        deadline: _operationDeadline,
      );
      if (cacheRaw) _ajaxCache.storeFetched(effective, response);
    }
    _currentBaseUrl = response.url;
    js.currentResponse = response;
    // Legado Max `bodyJs` transforms the body before loginCheckJs
    // sees it. [cacheRaw] stored the raw response above, so every
    // replay re-applies the script to the same input (and a
    // java.ajax inside it replays through the usual slot cache).
    final transformed = _applyBodyJs(effective, response);
    js.currentResponse = transformed;
    // Legado hands every HTTP status to loginCheckJs (a 401/403 body is how
    // sources detect an expired token and trigger re-login); only a response
    // that still fails after the check surfaces as an HTTP error.
    final checked = await _applyLoginCheck(effective, transformed);
    js.currentResponse = checked;
    if (checked.statusCode < 200 || checked.statusCode >= 300) {
      // Never surface a bare status: log and report the host, body
      // size and the JSON code/message when the source sent one.
      final diagnosis = _responseDiagnosis(
        checked.body,
        statusCode: checked.statusCode,
        requestHeaders: effective.headers,
      );
      final host = Uri.tryParse(checked.url)?.host ?? '';
      _debug(
        allowErrorStatus ? 'java.ajax' : '网络',
        '请求失败：$host $diagnosis',
        error: true,
      );
      if (!allowErrorStatus) {
        throw SourceHttpException('书源接口返回错误：$host $diagnosis');
      }
    }
    return checked;
  }

  /// One raw fetch attempt: `data:` payload, WebView channel
  /// (`webView` option), source-specified proxy (`proxy` option), or
  /// the guarded HTTP stack. Retry policy lives in
  /// [_fetchWithLoginCheck]; loginCheckJs runs once, after retries.
  Future<JsAjaxResponse> _fetchRaw(JsAjaxRequest request) async {
    if (request.url.toLowerCase().startsWith('data:')) {
      return _dataUriResponse(request);
    }
    // Legado concurrentRate: every real request of this source
    // (page, ajax, WebView load, retry attempt) takes a slot.
    await SourceRateLimiters.forSource(source.key).acquire(_effectiveRate);
    final timeout = _requestTimeout(explicitMs: request.timeoutMs);
    if (request.webView) {
      // Like Legado's BackstageWebView this is a GET page load:
      // method/body/charset do not apply to the WebView channel.
      if (request.proxy != null) {
        // The platform WebView only honours the system proxy; a
        // per-request source proxy cannot be applied to it, and
        // silently ignoring it would route traffic unexpectedly.
        throw SourceRuleException('书源 webView 与 proxy 选项不能同时使用');
      }
      final handler = webViewHandler;
      final result = handler != null
          ? await handler(
              JsWebViewRequest(
                url: request.url,
                js: request.webJs,
                delayMs: request.webViewDelayMs,
                headers: request.headers,
                useCookieJar: source.enabledCookieJar,
                timeoutMs: timeout.inMilliseconds,
                title: source.bookSourceName,
              ),
            )
          : await promptSourceWebView(
              JsWebViewRequest(
                url: request.url,
                js: request.webJs,
                delayMs: request.webViewDelayMs,
                headers: request.headers,
                useCookieJar: source.enabledCookieJar,
                timeoutMs: timeout.inMilliseconds,
                title: source.bookSourceName,
              ),
              sourceName: source.bookSourceName,
            );
      final body = request.returnsHex
          ? _hexOfBytes(utf8.encode(result.body))
          : result.body;
      return JsAjaxResponse(
        url: result.url,
        statusCode: result.statusCode,
        body: body,
        reasonPhrase: result.statusCode == 200 ? 'OK' : '',
        elapsedMilliseconds: result.elapsedMilliseconds,
      );
    }
    SourceProxySpec? proxySpec;
    final proxyText = request.proxy;
    if (proxyText != null) {
      try {
        proxySpec = parseSourceProxy(proxyText);
      } on FormatException catch (e) {
        throw SourceRuleException(e.message);
      }
    }
    final res = await SourceHttp.request(
      request.url,
      method: request.method,
      body: request.body,
      headers: request.headers,
      charset: request.charset,
      responseType: request.responseType,
      timeout: timeout,
      allowErrorStatus: true,
      useCookieJar: source.enabledCookieJar,
      proxy: proxySpec,
    );
    return JsAjaxResponse.fromHttpResult(res);
  }

  /// Legado `js` URL option: evaluated before the request with
  /// `result` bound to the current URL and `baseUrl` to the page /
  /// source URL. A returned string replaces the URL (it may itself
  /// carry a `,{options}` suffix, whose options then override; a
  /// nested `js` option is ignored so it cannot loop). A returned
  /// object overrides individual request options. Anything else
  /// keeps the original request. The option is cleared either way,
  /// so retries/replays of this fetch never re-run it.
  JsAjaxRequest _applyUrlJs(JsAjaxRequest request) {
    final script = request.js!;
    final dynamic value;
    try {
      value = js.eval(
        script,
        bindings: <String, dynamic>{
          'result': request.url,
          'baseUrl': _ruleBaseUrl.isNotEmpty
              ? _ruleBaseUrl
              : source.bookSourceUrl,
        },
      );
    } on NeedJsAjax {
      rethrow;
    } on NeedJsBrowser {
      rethrow;
    } on NeedJsVerification {
      rethrow;
    } on NeedJsWebView {
      rethrow;
    } on LegadoJsException catch (e) {
      throw SourceRuleException('书源 js 选项执行失败：${e.message}');
    }
    final base = request.copyWith(clearJs: true);
    if (value is String && value.trim().isNotEmpty) {
      final spec = parseLegadoUrlSpec(value.trim(), baseUrl: request.url);
      if (spec.url.isEmpty) return base;
      if (spec.optionsJson == null) return base.copyWith(url: spec.url);
      // Only options the returned suffix actually declares override
      // the original request (a bare {"retry":1} must not reset a
      // POST to GET or drop its body/proxy).
      final declared = <String>{};
      try {
        final decoded = jsonDecode(spec.optionsJson!);
        if (decoded is Map) {
          declared.addAll(decoded.keys.map((k) => k.toString().toLowerCase()));
        }
      } catch (_) {}
      bool has(String name) => declared.contains(name);
      return base.copyWith(
        url: spec.url,
        method: has('method') ? spec.method : base.method,
        body: has('body') ? spec.body : base.body,
        clearBody: has('body') && spec.body == null,
        headers: has('headers')
            ? _mergeRequestHeaders(base.headers, spec.headers)
            : base.headers,
        charset: has('charset') ? spec.charset : base.charset,
        timeoutMs: has('timeout') ? spec.timeoutMs : base.timeoutMs,
        responseType: has('type') ? spec.responseType : base.responseType,
        webView: has('webview') ? spec.webView : base.webView,
        webJs: has('webjs') ? spec.webJs : base.webJs,
        webViewDelayMs: has('webviewdelaytime')
            ? spec.webViewDelayMs
            : base.webViewDelayMs,
        retry: has('retry') ? spec.retry : base.retry,
        proxy: has('proxy') ? spec.proxy : base.proxy,
        clearProxy: has('proxy') && spec.proxy == null,
        bodyJs: has('bodyjs') ? spec.bodyJs : base.bodyJs,
        clearBodyJs: has('bodyjs') && spec.bodyJs == null,
      );
    }
    if (value is Map) {
      final options = <String, dynamic>{
        for (final entry in value.entries)
          entry.key.toString().toLowerCase(): entry.value,
      };
      String? text(String name) {
        final v = options[name];
        if (v == null) return null;
        final t = v.toString().trim();
        return t.isEmpty ? null : t;
      }

      final headers = <String, String>{...base.headers};
      final rawHeaders = options['headers'];
      if (rawHeaders is Map) {
        for (final entry in rawHeaders.entries) {
          headers[entry.key.toString()] = entry.value.toString();
        }
      }
      final urlText = text('url');
      final timeoutValue = options['timeout'];
      return base.copyWith(
        url: urlText == null
            ? base.url
            : resolveLegadoUrl(urlText, request.url),
        method: text('method')?.toUpperCase() ?? base.method,
        body: options.containsKey('body')
            ? options['body']?.toString()
            : base.body,
        clearBody: options.containsKey('body') && options['body'] == null,
        headers: headers,
        charset: text('charset') ?? base.charset,
        timeoutMs: timeoutValue is num
            ? timeoutValue.toInt()
            : int.tryParse('${timeoutValue ?? ''}') ?? base.timeoutMs,
        responseType: text('type') ?? base.responseType,
        webView: options.containsKey('webview')
            ? legadoOptionBool(options['webview'])
            : base.webView,
        webJs: text('webjs') ?? base.webJs,
        webViewDelayMs:
            legadoOptionDelayMs(options['webviewdelaytime']) ??
            base.webViewDelayMs,
        retry: options.containsKey('retry')
            ? legadoOptionRetry(options['retry'])
            : base.retry,
        proxy: text('proxy') ?? base.proxy,
        bodyJs: options.containsKey('bodyjs') ? text('bodyjs') : base.bodyJs,
        clearBodyJs: options.containsKey('bodyjs') && text('bodyjs') == null,
      );
    }
    return base;
  }

  /// Legado Max `bodyJs` URL option: evaluated once the response
  /// body is in hand, with `result`/`src` bound to the body and
  /// `baseUrl` to the final URL. A returned string becomes the new
  /// body; anything else keeps the original. XML responses skip
  /// the script entirely (Max semantics). A broken script is
  /// logged and the original body is used — it must not destroy
  /// an otherwise-working page — while pending ajax/browser/
  /// verification requests propagate so the replay loop can serve
  /// them (`java.ajax` inside bodyJs works like anywhere else).
  JsAjaxResponse _applyBodyJs(JsAjaxRequest request, JsAjaxResponse response) {
    final script = request.bodyJs;
    if (script == null || script.trim().isEmpty) return response;
    final contentType = (response.headers['content-type'] ?? '').toLowerCase();
    if (contentType.contains('xml')) return response;
    final previousRequest = js.currentRequest;
    js.currentRequest = request;
    try {
      final value = js.eval(
        unwrapJsScript(script),
        bindings: <String, dynamic>{
          'result': response.body,
          'src': response.body,
          'baseUrl': response.url,
        },
      );
      if (value is! String) return response;
      return JsAjaxResponse(
        url: response.url,
        statusCode: response.statusCode,
        body: value,
        headers: response.headers,
        headerValues: response.headerValues,
        reasonPhrase: response.reasonPhrase,
        elapsedMilliseconds: response.elapsedMilliseconds,
      );
    } on NeedJsAjax {
      rethrow;
    } on NeedJsBrowser {
      rethrow;
    } on NeedJsVerification {
      rethrow;
    } on NeedJsWebView {
      rethrow;
    } catch (e) {
      _debug('bodyJs', '执行失败，沿用原响应：$e', error: true);
      return response;
    } finally {
      js.currentRequest = previousRequest;
    }
  }

  /// `data:` URLs are local payloads in Legado (used by sources to pass a
  /// chapter/book id through a page request). With a `type` option Legado
  /// returns the payload bytes hex-encoded, matching AnalyzeUrl.type.
  JsAjaxResponse _dataUriResponse(JsAjaxRequest request) {
    final raw = request.url;
    final comma = raw.indexOf(',');
    if (comma < 0) throw SourceRuleException('数据链接格式不正确');
    final header = raw.substring(5, comma);
    final payload = raw.substring(comma + 1);
    List<int> bytes;
    if (header.toLowerCase().contains(';base64')) {
      try {
        bytes = base64Decode(payload.replaceAll(RegExp(r'\s+'), ''));
      } catch (_) {
        bytes = <int>[];
      }
    } else {
      try {
        bytes = utf8.encode(Uri.decodeComponent(payload));
      } catch (_) {
        bytes = utf8.encode(payload);
      }
    }
    final body = request.returnsHex
        ? _hexOfBytes(bytes)
        : utf8.decode(bytes, allowMalformed: true);
    final contentType = header.split(';').first.trim();
    return JsAjaxResponse(
      url: raw,
      statusCode: 200,
      body: body,
      headers: <String, String>{
        if (contentType.isNotEmpty) 'content-type': contentType,
      },
      reasonPhrase: 'OK',
    );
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
    if (checkJs.isEmpty) return response;
    if (_loginCheckDepth >= 3) {
      _debug(
        'loginCheckJs',
        '嵌套超过 3 层，跳过本次检查（HTTP ${response.statusCode}，'
            '响应 ${response.body.length} 字符）',
        error: true,
      );
      return response;
    }
    _loginCheckDepth++;
    final previousRequest = js.currentRequest;
    js.currentRequest = request;
    try {
      final value = js.eval(
        checkJs,
        bindings: {
          'result': js.bindResponse(response),
          'baseUrl': response.url,
          'src': response.body,
        },
      );
      return loginCheckReplacement(value, response) ?? response;
    } on NeedJsAjax {
      rethrow;
    } on NeedJsBrowser {
      rethrow;
    } on NeedJsVerification {
      rethrow;
    } catch (e) {
      // Broken check JS (or a missing QuickJS bridge) must never
      // break an otherwise-working page, but it must not fail
      // silently either: log the original JS error.
      _debug(
        'loginCheckJs',
        '执行失败，沿用原响应（HTTP ${response.statusCode}，'
            '响应 ${response.body.length} 字符）：$e',
        error: true,
      );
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

  /// Builds one page request from every form of Legado URL using the same
  /// options parser: search/discover, bookInfo, TOC and chapter addresses.
  /// Per-request headers override source headers case-insensitively.
  JsAjaxRequest _pageRequestFor(String rawUrl) {
    if (rawUrl.trim().isEmpty) {
      throw SourceRuleException('书源规则缺少网址');
    }
    final spec = parseUrlSpec(rawUrl);
    if (spec.url.trim().isEmpty) {
      throw SourceRuleException('书源规则缺少网址');
    }
    return JsAjaxRequest(
      url: spec.url,
      method: spec.method,
      body: spec.body,
      headers: _mergeRequestHeaders(_effectiveBaseHeaders(), spec.headers),
      charset: spec.charset,
      timeoutMs: spec.timeoutMs,
      responseType: spec.responseType,
      webView: spec.webView,
      webJs: spec.webJs,
      webViewDelayMs: spec.webViewDelayMs,
      retry: spec.retry,
      proxy: spec.proxy,
      js: spec.js,
      bodyJs: spec.bodyJs,
      kind: 'page',
    );
  }

  // ------------------------------------------------------------- operations

  /// One public source operation gets one cumulative JavaScript CPU
  /// budget, shared by every per-item/per-chapter/fallback eval it
  /// performs and across ajax replays. The outermost operation
  /// also owns the replay loop: when JS issues java.ajax (or
  /// loginCheckJs re-requests via getStrResponse), the request is
  /// fetched asynchronously and the operation re-runs with the
  /// response cached. Total wall time is bounded by the source's
  /// respondTime when set (honoured up to a 30-minute anti-hang
  /// ceiling), else 10 minutes. Slow sources are given ample
  /// time; these bounds only stop a permanently hung operation.
  /// The engine owns one QuickJS runtime and one replay cache, so
  /// independent public operations on this source are serialised. A
  /// second bookInfo/chapters call arriving while the first is awaiting
  /// HTTP used to interleave cache entries on the same runtime, which
  /// could loop until the fetch budget ran out (detail page freeze).
  static final Object _operationZoneKey = Object();
  Future<void> _operationTail = Future<void>.value();

  Future<T> _withBudget<T>(String? stage, Future<T> Function() action) {
    if (identical(Zone.current[_operationZoneKey], this)) {
      return _runNestedBudget(action);
    }
    final previous = _operationTail;
    final gate = Completer<void>();
    _operationTail = gate.future;
    return previous
        .then(
          (_) => runZoned(
            () => _runBudgeted(stage, action),
            zoneValues: {_operationZoneKey: this},
          ),
        )
        .whenComplete(gate.complete);
  }

  Future<T> _runNestedBudget<T>(Future<T> Function() action) async {
    final js = this.js;
    js.beginOperation();
    try {
      return await action();
    } finally {
      js.endOperation();
    }
  }

  Future<T> _runBudgeted<T>(String? stage, Future<T> Function() action) async {
    final js = this.js;
    _ajaxCache.clear();
    _verificationCache.clear();
    _browserCache.clear();
    _webViewCache.clear();
    _sourceHeaderResolved = false;
    _resolvedSourceHeader = const <String, String>{};
    _currentRuleBaseUrl = '';
    _jsContent = null;
    _jsContentBaseUrl = null;
    final respondMs = source.respondTimeMs;
    // Declared respondTime honoured up to the anti-hang ceiling; a
    // small value never shrinks the budget below a minute.
    final wallMs = respondMs > 0
        ? respondMs.clamp(60000, maxOperationTimeout.inMilliseconds)
        : defaultOperationTimeout.inMilliseconds;
    _operationDeadline = DateTime.now().add(Duration(milliseconds: wallMs));
    js.beginOperation();
    try {
      return await runWithAjaxReplay<T>(
        () async {
          await _ensureSourceHeaders();
          return action();
        },
        cache: _ajaxCache,
        fetcher: _fetchAjax,
        deadline: _operationDeadline,
        limitMessage: () =>
            '书源 JS 请求次数过多或操作超时（上限 '
            '${maxOperationTimeout.inSeconds} 秒），请看调试日志',
        verificationCache: _verificationCache,
        verificationHandler: (request) => promptSourceVerification(
          request,
          sourceName: source.bookSourceName,
          headers: _effectiveBaseHeaders(),
          useCookieJar: source.enabledCookieJar,
        ),
        browserCache: _browserCache,
        browserHandler: (request) {
          final custom = browserHandler;
          if (custom != null) return custom(request);
          return promptSourceBrowser(
            request,
            sourceName: source.bookSourceName,
          );
        },
        webViewCache: _webViewCache,
        webViewHandler: (request) {
          final custom = webViewHandler;
          if (custom != null) return custom(request);
          return promptSourceWebView(
            request,
            sourceName: source.bookSourceName,
          );
        },
      );
    } on StateError catch (e) {
      if (stage != null) _debug(stage, '失败：${e.message}', error: true);
      throw SourceRuleException(e.message);
    } catch (e) {
      // No stage fails silently: the original error (JS exception
      // text, HTTP status, timeout) lands in the debug log under
      // its stage before propagating to the caller.
      if (stage != null) _debug(stage, '失败：$e', error: true);
      rethrow;
    } finally {
      js.endOperation();
      _operationDeadline = null;
    }
  }

  /// Runs a loginUi button action the Legado way: the saved
  /// login info is stored first, then the source's loginUrl
  /// script (function definitions) plus the button's action
  /// expression execute with jsLib, java.ajax, cookie and
  /// source.getLoginInfoMap available. Returns toast messages
  /// the script reported (java.longToast), newest last.
  ///
  /// With [throwOnError] true, a JS exception (including a missing
  /// `login()` when [action] is empty) is rethrown instead of being
  /// reported as a successful no-op. [bindings] adds per-action values
  /// such as `result`, `book`, `chapter` or `isLongClick`; `loginInfo`
  /// and `baseUrl` are always exposed as JS variables.
  Future<List<String>> runLoginAction(
    String action, {
    Map<String, String> loginInfo = const <String, String>{},
    bool throwOnError = false,
    Map<String, dynamic> bindings = const <String, dynamic>{},
  }) {
    return _withBudget('登录', () async {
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
        // Confirm-button semantics: an action-less login form confirms by
        // calling login(). A script that does not define it must not look
        // like a successful login to callers that opt into error reporting.
        body.writeln(
          "if (typeof login !== 'function') throw new Error('登录脚本未定义 login() 函数');"
          ' login();',
        );
      }
      if (body.toString().trim().isEmpty) {
        throw SourceRuleException('该书源没有可执行的登录脚本');
      }
      final actionBindings = <String, dynamic>{
        'baseUrl': source.bookSourceUrl,
        ...bindings,
        'loginInfo': JsJavaMap(Map<String, dynamic>.from(loginInfo)),
      };
      final rawResult = bindings['result'];
      if (rawResult is Map) {
        actionBindings['result'] = JsJavaMap(
          Map<String, dynamic>.from(rawResult),
        );
      }
      try {
        js.eval(body.toString(), bindings: actionBindings);
      } on LegadoJsException catch (e) {
        _debug('登录', '登录脚本执行失败：${e.message}', error: true);
        if (throwOnError) rethrow;
      }
      return List<String>.of(js.toastMessages);
    });
  }

  /// Strips a whole-script `@js:` / `<js>…</js>` wrapper, returning
  /// bare JS statements (eventListener / preUpdateJs / coverDecodeJs
  /// are authored in all three shapes).
  static String unwrapJsScript(String script) {
    var text = script.trim();
    if (text.toLowerCase().startsWith('@js:')) {
      text = text.substring(4).trim();
    } else if (text.toLowerCase().startsWith('<js>')) {
      final end = text.toLowerCase().lastIndexOf('</js>');
      if (end > 4) text = text.substring(4, end).trim();
    }
    return text;
  }

  /// `ruleToc.preUpdateJs`: runs before the TOC fetch with a
  /// mutable `book` binding. A returned string, a returned
  /// `{tocUrl: …}` map, or a mutated `book.tocUrl` replaces the
  /// TOC address. Script errors are logged and the original
  /// address is used (a broken hook must not break the TOC);
  /// pending ajax/browser requests still replay normally.
  String _runPreUpdateJs(SourceBookInfo info) {
    final script = unwrapJsScript(source.rule('toc', 'preUpdateJs'));
    if (script.isEmpty) return info.tocUrl;
    final book = <String, dynamic>{
      'name': info.name,
      'author': info.author,
      'bookUrl': info.bookUrl,
      'tocUrl': info.tocUrl,
      'coverUrl': info.coverUrl,
      'intro': info.intro,
      'kind': info.kind,
      'lastChapter': info.lastChapter,
      'wordCount': info.wordCount,
    };
    try {
      final value = js.eval(
        '$script\n;JSON.stringify({__moliBook: book})',
        bindings: <String, dynamic>{
          'baseUrl': info.bookUrl,
          'book': book,
          'result': info.tocUrl,
        },
      );
      String? candidate;
      if (value is String && value.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(value);
          if (decoded is Map && decoded['__moliBook'] is Map) {
            candidate = (decoded['__moliBook'] as Map)['tocUrl']
                ?.toString()
                .trim();
          } else {
            candidate = value.trim();
          }
        } catch (_) {
          candidate = value.trim();
        }
      } else if (value is Map) {
        candidate = (value['tocUrl'] ?? value['url'])?.toString().trim();
      }
      if (candidate != null && candidate.isNotEmpty) {
        final resolved = _resolvePageUrl(candidate, info.bookUrl);
        if (resolved.isNotEmpty) {
          _debug('目录', 'preUpdateJs 改写目录地址');
          return resolved;
        }
      }
    } on NeedJsAjax {
      rethrow;
    } on NeedJsBrowser {
      rethrow;
    } on NeedJsVerification {
      rethrow;
    } on NeedJsWebView {
      rethrow;
    } catch (e) {
      _debug('目录', 'preUpdateJs 执行失败，沿用原目录地址：$e', error: true);
    }
    return info.tocUrl;
  }

  /// `coverDecodeJs`: transforms downloaded cover bytes. Bindings:
  /// `result` = byte array, `src`/`baseUrl` = cover URL. The script
  /// may return a byte array, a base64/hex string, or a data URI.
  /// Any failure (or an oversized/empty result) keeps the original
  /// bytes — a broken decode hook must not lose the cover.
  Future<Uint8List> decodeCoverBytes(
    Uint8List bytes, {
    required String coverUrl,
  }) {
    final script = unwrapJsScript(source.coverDecodeJs);
    if (script.isEmpty || bytes.isEmpty) return Future<Uint8List>.value(bytes);
    return _withBudget('封面', () async {
      try {
        final value = js.eval(
          script,
          bindings: <String, dynamic>{
            'baseUrl': coverUrl,
            'src': coverUrl,
            'result': bytes.toList(growable: false),
          },
        );
        final decoded = _bytesFromJsValue(value);
        if (decoded == null ||
            decoded.isEmpty ||
            decoded.length > 8 * 1024 * 1024) {
          return bytes;
        }
        return decoded;
      } on NeedJsAjax {
        rethrow;
      } on NeedJsBrowser {
        rethrow;
      } on NeedJsVerification {
        rethrow;
      } on NeedJsWebView {
        rethrow;
      } catch (e) {
        _debug('封面', 'coverDecodeJs 执行失败，沿用原图：$e', error: true);
        return bytes;
      }
    });
  }

  static Uint8List? _bytesFromJsValue(dynamic value) {
    if (value is List) {
      final out = Uint8List(value.length);
      for (var i = 0; i < value.length; i++) {
        final item = value[i];
        if (item is! num) return null;
        out[i] = item.toInt() & 0xff;
      }
      return out;
    }
    if (value is String) {
      var text = value.trim();
      if (text.isEmpty) return null;
      if (text.toLowerCase().startsWith('data:')) {
        final comma = text.indexOf(',');
        if (comma < 0) return null;
        text = text.substring(comma + 1).trim();
      }
      final compact = text.replaceAll(RegExp(r'\s+'), '');
      if (compact.length >= 2 &&
          compact.length.isEven &&
          RegExp(r'^[0-9a-fA-F]+$').hasMatch(compact) &&
          // A short all-hex string is more likely base64 text than
          // a tiny image; only treat long hex as bytes.
          compact.length >= 64) {
        return Uint8List.fromList(<int>[
          for (var i = 0; i < compact.length; i += 2)
            int.parse(compact.substring(i, i + 2), radix: 16),
        ]);
      }
      try {
        return base64Decode(compact);
      } catch (_) {
        return null;
      }
    }
    if (value is Map) {
      final inner = value['bytes'] ?? value['data'] ?? value['result'];
      if (inner != null) return _bytesFromJsValue(inner);
    }
    return null;
  }

  /// Runs the source's `eventListener` （回调操作； Legado Max
  /// sources without one fall back to `ruleContent.callBackJs`)
  /// and/or a custom button's own [action] for one book event.
  /// Bindings: `event` (also `result`), `book`, `chapter`,
  /// `isLongClick`, `button`, `title`.
  /// Returns toast messages plus the `java.reGetBook()` /
  /// `java.refreshTocUrl()` requests the script made.
  Future<({List<String> toasts, bool reGetBook, bool refreshToc})>
  runSourceEvent(
    String event, {
    Map<String, dynamic> book = const <String, dynamic>{},
    Map<String, dynamic> chapter = const <String, dynamic>{},
    bool isLongClick = false,
    String buttonTitle = '',
    String action = '',
  }) {
    return _withBudget('事件', () async {
      js.toastMessages.clear();
      final bindings = <String, dynamic>{
        'baseUrl': (book['bookUrl'] ?? source.bookSourceUrl).toString(),
        'event': event,
        'result': event,
        'book': Map<String, dynamic>.of(book),
        'chapter': Map<String, dynamic>.of(chapter),
        'isLongClick': isLongClick,
        'button': buttonTitle,
        'title': (chapter['title'] ?? '').toString(),
      };
      final listener = unwrapJsScript(source.eventListener);
      if (listener.isNotEmpty) {
        final script = listener.contains('function eventListener')
            ? '$listener\n;eventListener(event, book, chapter, isLongClick);'
            : listener;
        js.eval(script, bindings: bindings);
      } else {
        // Legado Max: with no eventListener script (absent or the
        // boolean form), `ruleContent.callBackJs` receives the
        // event instead. Both a `function callBackJs(...) {...}`
        // definition and bare statements are honoured; bindings
        // already carry event/result/book/chapter/isLongClick/title.
        final callBack = unwrapJsScript(source.callBackJs);
        if (callBack.isNotEmpty) {
          final definesFunction = RegExp(
            r'(?:function\s+callBackJs\s*\(|'
            r'(?:var|let|const)\s+callBackJs\s*=|'
            r'callBackJs\s*=\s*function\b)',
          ).hasMatch(callBack);
          final script = definesFunction
              ? '$callBack\n;callBackJs(event, result, book, chapter, '
                    'isLongClick, title);'
              : callBack;
          js.eval(script, bindings: bindings);
        }
      }
      final act = unwrapJsScript(action);
      if (act.isNotEmpty) {
        js.eval(act, bindings: bindings);
      }
      return (
        toasts: List<String>.of(js.toastMessages),
        reGetBook: js.reGetBookRequested,
        refreshToc: js.refreshTocRequested,
      );
    });
  }

  Future<List<SourceBookItem>> search(String keyword, {int page = 1}) {
    return _withBudget('搜索', () async {
      if (source.searchUrl.trim().isEmpty) {
        throw SourceRuleException('这个书源没有配置搜索规则');
      }
      final rawUrl = evalString(
        source.searchUrl,
        extra: {'key': keyword, 'page': page},
      );
      if (rawUrl.isEmpty) {
        throw SourceRuleException(
          '搜索链接生成失败：searchUrl 规则对关键词「$keyword」第 $page 页返回空',
        );
      }
      final fetchedPage = await _fetchPageWithHeaders(rawUrl);
      final fetched = fetchedPage.response;
      final finalUrl = fetched.url;
      if (_searchMatchesBookUrlPattern(finalUrl)) {
        final info = _evaluateBookInfo(
          fetched.body,
          finalUrl,
          statusCode: fetched.statusCode,
          requestHeaders: fetchedPage.requestHeaders,
        );
        if (info.name.isEmpty) {
          _debug(
            '搜索',
            '列表为空：搜索直达详情页但书名未取到，'
                '${_responseDiagnosis(fetched.body, statusCode: fetched.statusCode, requestHeaders: fetchedPage.requestHeaders)}',
            error: true,
          );
          return const <SourceBookItem>[];
        }
        return <SourceBookItem>[
          SourceBookItem(
            sourceUrl: source.bookSourceUrl,
            title: info.name,
            author: info.author,
            coverUrl: info.coverUrl,
            intro: info.intro,
            kind: info.kind,
            lastChapter: info.lastChapter,
            wordCount: info.wordCount,
            bookUrl: info.bookUrl,
          ),
        ];
      }
      final items = _parseBookList(
        'search',
        fetched.body,
        baseUrl: finalUrl,
        statusCode: fetched.statusCode,
        requestHeaders: fetchedPage.requestHeaders,
      );
      _debug(
        '搜索',
        '关键词「$keyword」第 $page 页 → ${items.length} 本'
            '${items.isEmpty ? '' : '，首本《${items.first.title}》'}',
      );
      return items;
    });
  }

  bool _searchMatchesBookUrlPattern(String finalUrl) {
    // BookSource keeps the complete source map so unmodeled Legado fields
    // survive import/export. bookUrlPattern is top-level in a source JSON.
    final pattern = (source.raw['bookUrlPattern'] ?? '').toString().trim();
    if (pattern.isEmpty) return false;
    try {
      return RegExp(pattern).hasMatch(finalUrl);
    } on FormatException {
      // A pattern unsupported by Dart's RegExp must not prevent the normal
      // BookList search path from working.
      return false;
    }
  }

  List<SourceBookItem> _parseBookList(
    String group,
    String body, {
    String? baseUrl,
    int? statusCode,
    Map<String, String> requestHeaders = const <String, String>{},
  }) {
    final listRule = source.rule(group, 'bookList');
    if (listRule.trim().isEmpty) {
      _debug(
        group == 'search' ? '搜索' : '发现',
        '列表为空：书源未配置 bookList 规则，'
        '${_responseDiagnosis(body, statusCode: statusCode, requestHeaders: requestHeaders)}',
        error: true,
      );
      return const <SourceBookItem>[];
    }
    final list = evalList(listRule, result: body);
    final out = <SourceBookItem>[];
    var droppedNoTitle = 0;
    var droppedNoUrl = 0;
    for (final raw in list) {
      // JSON items are maps; HTML selector items are elements;
      // regex list items are strings re-matched by field rules.
      final dynamic item = raw is Map ? Map<String, dynamic>.from(raw) : raw;
      String f(String name) =>
          evalString(source.rule(group, name), result: item);
      final title = f('name');
      if (title.isEmpty) {
        droppedNoTitle++;
        continue;
      }
      final base = baseUrl ?? source.bookSourceUrl;
      final bookUrl = _resolvePageUrl(f('bookUrl'), base);
      if (bookUrl.isEmpty) {
        droppedNoUrl++;
        continue;
      }
      out.add(
        SourceBookItem(
          sourceUrl: source.bookSourceUrl,
          title: title,
          author: f('author'),
          coverUrl: _resolvePageUrl(f('coverUrl'), base),
          intro: f('intro'),
          kind: f('kind'),
          lastChapter: f('lastChapter'),
          wordCount: f('wordCount'),
          bookUrl: bookUrl,
        ),
      );
    }
    if (out.isEmpty) {
      // An empty list must be diagnosable from the debug log alone:
      // distinguish a source-side error payload (JSON code/message,
      // e.g. a rejected signature returning HTTP 200) from a rule
      // that matched nothing and from items dropped by field rules.
      var detail = 'bookList 命中 ${list.length} 条';
      if (droppedNoTitle > 0 || droppedNoUrl > 0) {
        detail += '，丢弃：无书名 $droppedNoTitle、无链接 $droppedNoUrl';
      }
      detail +=
          '，${_responseDiagnosis(body, statusCode: statusCode, requestHeaders: requestHeaders)}';
      _debug(group == 'search' ? '搜索' : '发现', '列表为空：$detail', error: true);
    }
    return out;
  }

  Future<List<SourceCategory>> exploreCategories() {
    return _withBudget('发现', () async {
      final rule = source.exploreUrl;
      if (rule.trim().isEmpty) {
        _debug('发现', '分类为空：书源未配置 exploreUrl 规则', error: true);
        return const <SourceCategory>[];
      }
      final value = evaluate(rule);
      try {
        final kinds = parseExploreUrlValue(value);
        final plainText = value is String && !value.trimLeft().startsWith('[');
        final categories = <SourceCategory>[
          for (final kind in kinds)
            // In the plain `title::url` format an entry without a URL is a
            // malformed line, not a tappable category. JSON categories may
            // deliberately omit the URL (group headings/selects), and keep
            // the pre-parser behaviour.
            if (!plainText || kind.url.trim().isNotEmpty)
              SourceCategory(
                title: kind.title,
                url: kind.url,
                type: kind.type,
                chars: kind.chars,
                defaultValue: kind.defaultValue,
                action: kind.action,
                flexGrow: kind.flexGrow,
                flexBasisPercent: kind.flexBasisPercent,
                wrapBefore: kind.wrapBefore,
              ),
        ];
        _debug(
          '发现',
          '分类 ${categories.length} 个'
              '${categories.isEmpty ? '（exploreUrl 解析出 0 个分类，规则返回值：${_preview('$value')}）' : '：${categories.take(6).map((c) => c.title).join('、')}'}',
          error: categories.isEmpty,
        );
        return categories;
      } on FormatException catch (e) {
        // A source-authoring mistake in exploreUrl should leave discovery
        // empty, not take down the whole source screen — but log the
        // exact parse error instead of swallowing it.
        _debug('发现', '分类解析失败：$e，规则返回值：${_preview('$value')}', error: true);
        return const <SourceCategory>[];
      }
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
    return _withBudget('发现', () async {
      if (category.action.trim().isNotEmpty) {
        js.refreshExploreRequested = false;
        js.eval(
          category.action,
          bindings: {
            'infoMap': JsJavaMap(<String, dynamic>{
              ...selectedValues,
              if (value.isNotEmpty) category.title: value,
            }),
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
    return _withBudget('发现', () async {
      if (category.url.trim().isEmpty) {
        _debug('发现', '分类「${category.title}」无链接（分组/筛选行），未请求', error: true);
        return const <SourceBookItem>[];
      }
      var raw = category.url.trim();
      if (_hasTemplate(raw) ||
          raw.startsWith('@js:') ||
          raw.startsWith('<js>')) {
        // Kind urls may be templates or JS returning the url
        // (select values are usually already baked in by the
        // regenerated exploreKinds).
        raw = stringify(evaluate(raw, extra: {'page': page, 'key': key}))
            .trim();
      }
      if (raw.isEmpty) {
        _debug(
          '发现',
          '分类「${category.title}」第 $page 页链接生成失败：分类 url 规则返回空',
          error: true,
        );
        return const <SourceBookItem>[];
      }
      final fetchedPage = await _fetchPageWithHeaders(raw);
      final fetched = fetchedPage.response;
      final items = _parseBookList(
        'explore',
        fetched.body,
        baseUrl: fetched.url,
        statusCode: fetched.statusCode,
        requestHeaders: fetchedPage.requestHeaders,
      );
      _debug('发现', '分类「${category.title}」第 $page 页 → ${items.length} 本');
      return items;
    });
  }

  Future<SourceBookInfo> bookInfo(String bookUrl) {
    return _withBudget('详情', () async {
      final fetchedPage = await _fetchPageWithHeaders(bookUrl);
      final page = fetchedPage.response;
      final info = _evaluateBookInfo(
        page.body,
        page.url,
        statusCode: page.statusCode,
        requestHeaders: fetchedPage.requestHeaders,
      );
      _debug(
        '详情',
        '《${info.name}》${info.author.isEmpty ? '' : ' · ${info.author}'}'
            ' · 目录 ${info.tocUrl.isEmpty ? '（空）' : Uri.tryParse(info.tocUrl)?.host ?? ''}'
            '${info.lastChapter.isEmpty ? '' : ' · 最新 ${info.lastChapter}'}',
      );
      return info;
    });
  }

  /// Evaluates bookInfo rules against an already fetched detail page. Search
  /// uses this too when the redirect target matches [bookUrlPattern], without
  /// fetching the same detail response twice. Relative fields belong to that
  /// final response URL, not necessarily the original request URL.
  SourceBookInfo _evaluateBookInfo(
    String body,
    String bookUrl, {
    int? statusCode,
    Map<String, String> requestHeaders = const <String, String>{},
  }) {
    dynamic data = body;
    // When init returns a JSON string, declarative rules below work
    // on the decoded value, but a pure @js:/<js> field rule must see
    // the original string as `result` (Legado keeps the init output
    // as the rule content verbatim). Decoding first turned
    // String(result) into "[object Object]" for scripts that
    // JSON.parse(result) themselves (e.g. 塔读 tocUrl extracting
    // bookInfo.id), silently emptying the TOC request.
    String? rawInitJson;
    final bookBinding = <String, dynamic>{
      'bookUrl': bookUrl,
      'tocUrl': '',
      'name': '',
      'author': '',
    };
    final initRule = source.rule('bookInfo', 'init');
    if (initRule.trim().isNotEmpty) {
      final v = evaluate(
        initRule,
        result: body,
        extra: <String, dynamic>{'book': bookBinding},
      );
      if (v is String) {
        final t = v.trim();
        if (t.startsWith('{') || t.startsWith('[')) {
          try {
            data = jsonDecode(t);
            rawInitJson = v;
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
    String f(String name) {
      final rule = source.rule('bookInfo', name);
      final trimmed = rule.trim().toLowerCase();
      final pureJs = trimmed.startsWith('@js:') || trimmed.startsWith('<js>');
      return evalString(
        rule,
        result: pureJs && rawInitJson != null ? rawInitJson : data,
        extra: <String, dynamic>{'book': bookBinding},
      );
    }

    final tocRaw = f('tocUrl');
    final downloadRule = source.rule('bookInfo', 'downloadUrls');
    final downloadUrls = <String>[];
    if (downloadRule.trim().isNotEmpty) {
      final seen = <String>{};
      for (final entry in evalList(
        downloadRule,
        result: data,
        extra: <String, dynamic>{'book': bookBinding},
      )) {
        for (final line in stringify(entry).split('\n')) {
          final resolved = _resolvePageUrl(line.trim(), bookUrl);
          final uri = Uri.tryParse(resolved);
          if (resolved.isEmpty ||
              uri == null ||
              (uri.scheme != 'http' && uri.scheme != 'https') ||
              !seen.add(resolved)) {
            continue;
          }
          downloadUrls.add(resolved);
          if (downloadUrls.length >= 20) break;
        }
        if (downloadUrls.length >= 20) break;
      }
    }
    final canReNameRule = source.rule('bookInfo', 'canReName');
    final canReName = canReNameRule.trim().isEmpty
        ? true
        : _legadoRuleIsTrue(f('canReName'));
    final name = f('name');
    final missing = <String>[
      if (name.isEmpty) '书名(name)',
      if (tocRaw.isEmpty) '目录地址(tocUrl)',
    ];
    if (missing.isNotEmpty) {
      _debug(
        '详情',
        '详情字段为空：${missing.join('、')}未取到，'
            '${_responseDiagnosis(body, statusCode: statusCode, requestHeaders: requestHeaders)}',
        error: true,
      );
    }
    return SourceBookInfo(
      bookUrl: bookUrl,
      tocUrl: _resolvePageUrl(tocRaw.isEmpty ? bookUrl : tocRaw, bookUrl),
      name: name,
      author: f('author'),
      coverUrl: _resolvePageUrl(f('coverUrl'), bookUrl),
      intro: f('intro'),
      kind: f('kind'),
      lastChapter: f('lastChapter'),
      wordCount: f('wordCount'),
      downloadUrls: downloadUrls,
      canReName: canReName,
    );
  }

  /// Loads the TOC page by page. [onPartial] fires after each
  /// page with the chapters so far (`complete: false`) and once
  /// at the end (`complete: true`), so the first page can render
  /// and open while later pages keep loading in the background.
  /// Declarative chapterUrl/updateTime/isVip/isPay rules are
  /// evaluated lazily per chapter on first access; JS field rules
  /// stay eager (operation-state dependent).
  Future<List<SourceChapterItem>> chapters(
    SourceBookInfo info, {
    void Function(List<SourceChapterItem> partial, bool complete)? onPartial,
  }) {
    return _withBudget('目录', () async {
      final out = <SourceChapterItem>[];
      final visited = <String>{};
      final extra = <String, dynamic>{
        'book': <String, dynamic>{
          'tocUrl': info.tocUrl,
          'bookUrl': info.bookUrl,
        },
      };
      var pagesRead = 0;
      // Empty-TOC diagnosis accumulators (see the log at the end).
      var listHits = 0;
      var droppedNoUrl = 0;
      var lastDiagnosis = '';

      Future<List<String>> readPage(String requested) async {
        if (pagesRead >= _maxTocPages) return const <String>[];
        final requestKey = _urlHistoryKey(requested);
        if (visited.contains(requestKey)) return const <String>[];
        final fetchedPage = await _fetchPageWithHeaders(requested);
        final page = fetchedPage.response;
        lastDiagnosis = _responseDiagnosis(
          page.body,
          statusCode: page.statusCode,
          requestHeaders: fetchedPage.requestHeaders,
        );
        final finalUrl = page.url;
        if (!visited.add(_urlHistoryKey(finalUrl))) return const <String>[];
        pagesRead++;
        final body = page.body;
        final list = evalList(
          source.rule('toc', 'chapterList'),
          result: body,
          extra: extra,
        );
        listHits += list.length;
        bool ruleIsJs(String field) {
          final rule = source.rule('toc', field).toLowerCase();
          return rule.contains('@js:') || rule.contains('<js>');
        }

        final lazyFields =
            !ruleIsJs('chapterUrl') &&
            !ruleIsJs('updateTime') &&
            !ruleIsJs('isVip') &&
            !ruleIsJs('isPay');
        for (final raw in list) {
          final dynamic item = raw is Map
              ? Map<String, dynamic>.from(raw)
              : raw;
          final title = evalString(
            source.rule('toc', 'chapterName'),
            result: item,
            extra: extra,
          );
          final volumeRule = source.rule('toc', 'isVolume');
          var isVolume = false;
          if (volumeRule.trim().isNotEmpty) {
            isVolume = _legadoRuleIsTrue(
              evalString(volumeRule, result: item, extra: extra),
            );
          }
          String resolveLocator() {
            final rawUrl = evalString(
              source.rule('toc', 'chapterUrl'),
              result: item,
              extra: extra,
            );
            if (rawUrl.isEmpty) return '';
            final spec = parseUrlSpec(rawUrl, baseUrl: finalUrl);
            return spec.url.isEmpty ? '' : spec.encode();
          }

          String resolveField(String field) {
            final rule = source.rule('toc', field);
            if (rule.trim().isEmpty) return '';
            return evalString(rule, result: item, extra: extra);
          }

          bool resolveFlag(String field) =>
              _legadoRuleIsTrue(resolveField(field));

          if (lazyFields) {
            out.add(
              SourceChapterItem.lazy(
                title: title.isEmpty ? '第 ${out.length + 1} 章' : title,
                resolveLocator: resolveLocator,
                resolveUpdateTime: () => resolveField('updateTime'),
                isVolume: isVolume,
                resolveIsVip: () => resolveFlag('isVip'),
                resolveIsPay: () => resolveFlag('isPay'),
              ),
            );
            continue;
          }
          final locator = resolveLocator();
          // A volume heading carries no chapter link; Legado keeps it as a
          // non-readable divider (BookChapterList fills a placeholder URL).
          if (locator.isEmpty && !isVolume) {
            droppedNoUrl++;
            continue;
          }
          out.add(
            SourceChapterItem(
              title: title.isEmpty ? '第 ${out.length + 1} 章' : title,
              locator: locator,
              updateTime: resolveField('updateTime'),
              isVolume: isVolume,
              isVip: resolveFlag('isVip'),
              isPay: resolveFlag('isPay'),
            ),
          );
        }
        onPartial?.call(List<SourceChapterItem>.of(out), false);
        return _nextPageUrls(
          source.rule('toc', 'nextTocUrl'),
          result: body,
          extra: extra,
          baseUrl: finalUrl,
        );
      }

      final tocUrl = _runPreUpdateJs(info);
      final firstNext = await readPage(tocUrl);
      if (firstNext.length == 1) {
        // A single next link is followed repeatedly (Legado chain mode).
        var next = firstNext.first;
        while (next.isNotEmpty && pagesRead < _maxTocPages) {
          if (visited.contains(_urlHistoryKey(next))) break;
          final following = await readPage(next);
          next = following.isEmpty ? '' : following.first;
        }
      } else if (firstNext.length > 1) {
        // Several links on the first page are parallel/alternative TOC
        // pages: Legado fetches each once and does not follow them further.
        for (final candidate in firstNext) {
          if (pagesRead >= _maxTocPages) break;
          if (candidate.trim().isEmpty) continue;
          if (visited.contains(_urlHistoryKey(candidate))) continue;
          await readPage(candidate);
        }
      }
      // Legado Max `ruleToc.formatJs`: per-chapter title hook run
      // once the whole TOC is assembled. Bindings: `index`/`gInt`
      // (1-based), `chapter` ({title, url}), `title`, and `result`
      // (the current title). A returned non-empty string replaces
      // the title; errors keep the original title and are logged.
      final tocFormatJs = unwrapJsScript(source.rule('toc', 'formatJs'));
      if (tocFormatJs.isNotEmpty && out.isNotEmpty) {
        for (var i = 0; i < out.length; i++) {
          final item = out[i];
          final index = i + 1;
          try {
            final value = js.eval(
              tocFormatJs,
              bindings: <String, dynamic>{
                'baseUrl': _ruleBaseUrl,
                'index': index,
                'gInt': index,
                'chapter': <String, dynamic>{
                  'title': item.title,
                  'url': item.locator,
                },
                'title': item.title,
                'result': item.title,
              },
            );
            if (value is String && value.trim().isNotEmpty) {
              out[i] = item.copyWith(title: value);
            }
          } on NeedJsAjax {
            rethrow;
          } on NeedJsBrowser {
            rethrow;
          } on NeedJsVerification {
            rethrow;
          } on NeedJsWebView {
            rethrow;
          } catch (e) {
            _debug(
              '目录',
              'ruleToc.formatJs 第 $index 章执行失败，沿用原标题：$e',
              error: true,
            );
          }
        }
      }
      if (out.isEmpty) {
        _debug(
          '目录',
          '目录为空：chapterList 命中 $listHits 条'
              '${droppedNoUrl > 0 ? '，丢弃无章节链接 $droppedNoUrl 条' : ''}'
              '，读了 $pagesRead 页，目录地址主机 '
              '${Uri.tryParse(info.tocUrl)?.host ?? '（无）'}'
              '${lastDiagnosis.isEmpty ? '' : '，$lastDiagnosis'}',
          error: true,
        );
      } else {
        _debug(
          '目录',
          '共 ${out.length} 章（$pagesRead 页），'
              '首章「${out.first.title}」末章「${out.last.title}」',
        );
      }
      onPartial?.call(List<SourceChapterItem>.of(out), true);
      return out;
    });
  }

  /// Evaluates a next-page rule into resolved HTTP(S) URLs. Legado's list
  /// rules may return a selector list or a JS/AJAX string containing one URL
  /// per line. Also supports a single rule string returning multiple listed
  /// links.
  List<String> _nextPageUrls(
    String rule, {
    required dynamic result,
    required Map<String, dynamic> extra,
    required String baseUrl,
  }) {
    if (rule.trim().isEmpty) return const <String>[];
    dynamic value = evaluate(rule, result: result, extra: extra);
    if (value is String) {
      final text = value.trim();
      if (text.startsWith('[')) {
        try {
          final decoded = jsonDecode(text);
          if (decoded is List) value = decoded;
        } catch (_) {}
      }
    }
    // Most sources expose a scalar string URL in `nextTocUrl` /
    // `nextContentUrl` (`$.next` or a plain `href` selector). A JS/list rule
    // can instead return several newline-separated candidates. Accept both
    // shapes; dropping a scalar string here makes multi-page chapters silently
    // return only their first page.
    final entries = <dynamic>[
      if (value is List) ...value else if (value != null) value,
    ];
    return entries
        .expand<String>((entry) => stringify(entry).split('\n'))
        .map((entry) => entry.trim())
        .where((entry) => entry.isNotEmpty)
        .map((entry) => _resolvePageUrl(entry, baseUrl))
        .where((entry) {
          final uri = Uri.tryParse(entry);
          return uri != null &&
              (uri.scheme == 'http' || uri.scheme == 'https') &&
              uri.host.isNotEmpty;
        })
        .toList(growable: false);
  }

  String _urlHistoryKey(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return url.trim();
    return uri.removeFragment().toString();
  }

  /// `ruleContent.webJs` (Legado/Max): the chapter page itself is
  /// loaded in the WebView and this script runs in the page; its
  /// return value replaces the page source. Equivalent to adding
  /// `{"webView":true,"webJs":...}` to the chapter URL options,
  /// unless the locator already declares its own webJs.
  String _withContentWebJs(String rawUrl) {
    final webJs = source.rule('content', 'webJs').trim();
    if (webJs.isEmpty) return rawUrl;
    final spec = parseUrlSpec(rawUrl);
    if (spec.webJs != null) return rawUrl;
    final options = <String, dynamic>{};
    if (spec.optionsJson != null) {
      try {
        final decoded = jsonDecode(spec.optionsJson!);
        if (decoded is Map) {
          options.addAll(Map<String, dynamic>.from(decoded));
        }
      } catch (_) {}
    }
    options['webView'] = true;
    options['webJs'] = webJs;
    return '${spec.url},${jsonEncode(options)}';
  }

  /// Fetches + decrypts one chapter body (HTML text, before block parsing).
  ///
  /// A content rule may split a chapter across pages with `nextContentUrl`.
  /// Each page's extracted HTML is collected before the final replacement, just
  /// like Legado's BookContent, and illustrations are decoded against their
  /// own response URL before joining. Pagination is bounded and cycles stop
  /// without dropping pages already read.
  Future<String> chapterContent(
    String locator, {
    String? bookUrl,
    String? bookName,
    String? chapterTitle,
  }) {
    return _withBudget('正文', () async {
      final initialSpec = parseUrlSpec(locator);
      if (initialSpec.url.isEmpty) throw SourceRuleException('章节地址为空');
      final visited = <String>{};
      final pages = <String>[];
      var lastDiagnosis = '';
      var lastExtractedChars = 0;
      final ruleExtra = <String, dynamic>{
        'book': <String, dynamic>{
          'bookUrl': bookUrl ?? '',
          'tocUrl': '',
          'name': bookName ?? '',
        },
        'chapter': <String, dynamic>{
          'url': locator.trim(),
          'title': chapterTitle ?? '',
        },
        if (chapterTitle != null) 'title': chapterTitle,
      };

      Future<_FetchedPage?> readPage(String rawUrl) async {
        final page = await _fetchPageWithHeaders(_withContentWebJs(rawUrl));
        final finalUrl = page.response.url;
        if (!visited.add(_urlHistoryKey(finalUrl))) return null;
        final pageUri = Uri.tryParse(finalUrl);
        if (pageUri == null) return null;
        final isHttp = pageUri.scheme == 'http' || pageUri.scheme == 'https';
        final imageBase = isHttp
            ? pageUri
            : (Uri.tryParse(source.bookSourceUrl) ?? pageUri);
        lastDiagnosis = _responseDiagnosis(
          page.response.body,
          statusCode: page.response.statusCode,
          requestHeaders: page.requestHeaders,
        );
        final rawHtml = _extractChapterHtml(
          page.response.body,
          extra: ruleExtra,
        );
        lastExtractedChars = rawHtml.trim().length;
        final html = inlineChapterImages
            ? await inlineLegadoChapterImages(
                rawHtml,
                pageUrl: imageBase,
                baseHeaders: page.requestHeaders,
                fetchImage: _fetchChapterImage,
              )
            : rawHtml;
        pages.add(html);
        return page;
      }

      // Legado: a single next link is followed repeatedly; several links on
      // the first page are alternative page links and are each read once.
      final first = await readPage(locator);
      if (first != null &&
          pages.length < _maxContentPages &&
          source.rule('content', 'nextContentUrl').trim().isNotEmpty) {
        final firstNext = _nextPageUrls(
          source.rule('content', 'nextContentUrl'),
          result: first.response.body,
          extra: const <String, dynamic>{},
          baseUrl: first.response.url,
        );
        if (firstNext.length == 1) {
          var next = firstNext.first;
          while (next.isNotEmpty && pages.length < _maxContentPages) {
            if (visited.contains(_urlHistoryKey(next))) break;
            final page = await readPage(next);
            if (page == null) break;
            final following = _nextPageUrls(
              source.rule('content', 'nextContentUrl'),
              result: page.response.body,
              extra: const <String, dynamic>{},
              baseUrl: page.response.url,
            );
            next = following.isEmpty ? '' : following.first;
          }
        } else if (firstNext.length > 1) {
          for (final next in firstNext) {
            if (pages.length >= _maxContentPages) break;
            if (visited.contains(_urlHistoryKey(next))) continue;
            await readPage(next);
          }
        }
      }

      // Reference joins before applying content.replaceRegex, so multiline
      // replacements can cross page boundaries.
      var text = applyReplaceRegex(pages.join('\n'));
      // ruleContent.formatJs: post-format hook over the joined
      // chapter text (`result` binding); a string return replaces
      // it, errors keep the unformatted text.
      final formatJs = unwrapJsScript(source.rule('content', 'formatJs'));
      if (formatJs.isNotEmpty && text.trim().isNotEmpty) {
        try {
          final formatted = js.eval(
            formatJs,
            bindings: <String, dynamic>{
              'baseUrl': _ruleBaseUrl,
              'result': text,
              'title': chapterTitle ?? '',
              ...ruleExtra,
            },
          );
          if (formatted is String && formatted.trim().isNotEmpty) {
            text = formatted;
          }
        } on NeedJsAjax {
          rethrow;
        } on NeedJsBrowser {
          rethrow;
        } on NeedJsVerification {
          rethrow;
        } on NeedJsWebView {
          rethrow;
        } catch (e) {
          _debug('正文', 'formatJs 执行失败，沿用原文：$e', error: true);
        }
      }
      if (text.trim().isEmpty) {
        final detail =
            '正文为空：读了 ${pages.length} 页，content 规则提取 '
            '$lastExtractedChars 字符'
            '${lastDiagnosis.isEmpty ? '' : '，$lastDiagnosis'}';
        _debug('正文', detail, error: true);
        throw SourceRuleException('$detail（可能需要登录或购买该章节）');
      }
      _debug(
        '正文',
        '「${chapterTitle ?? ''}」${pages.length} 页共 ${text.length} 字：${_preview(text)}',
      );
      return text;
    });
  }

  Future<_FetchedPage> _fetchPageWithHeaders(String rawUrl) async {
    final spec = parseUrlSpec(rawUrl);
    final request = _pageRequestFor(rawUrl);
    final response = await _fetchWithLoginCheck(request, cacheRaw: true);
    final optionsJson = spec.optionsJson;
    _currentRuleBaseUrl = optionsJson == null || optionsJson.isEmpty
        ? response.url
        : '${response.url},$optionsJson';
    return _FetchedPage(response, request.headers);
  }

  String _extractChapterHtml(
    String responseBody, {
    Map<String, dynamic>? extra,
  }) {
    final rule = source.rule('content', 'content');
    if (!rule.contains('hexToStr')) {
      return evalString(rule, result: responseBody, extra: extra);
    }
    // 有的源（如连尚读书）正文接口把「hex 文本」换成了同字节的 base64 文本，
    // 规则里的 hexToStr 仍按旧约定解码，于是整条规则空转。先用原样正文试一次，
    // 空或失败再把响应字节 hex 化后重试，规则本身不用改。
    String html;
    try {
      html = evalString(rule, result: responseBody, extra: extra);
    } on LegadoJsException {
      html = '';
    }
    if (html.trim().isEmpty) {
      try {
        html = evalString(rule, result: _hexOfUtf8(responseBody), extra: extra);
      } on LegadoJsException catch (e) {
        if (e.message.contains('RSA ')) {
          throw SourceRuleException('这一章需要登录或购买后才能阅读，暂时无法获取正文');
        }
        rethrow;
      }
    }
    return html;
  }

  /// One image is optional content: failures are returned as null so the
  /// helper leaves the original image untouched. The normal SourceHttp limits,
  /// URL network guard, timeout and cookie jar still apply.
  Future<LegadoImagePayload?> _fetchChapterImage(
    Uri uri,
    Map<String, String> headers,
  ) async {
    try {
      final result = await SourceHttp.request(
        uri.toString(),
        method: 'GET',
        headers: headers,
        timeout: _requestTimeout(),
        useCookieJar: source.enabledCookieJar,
      );
      final bytes = result.bytes;
      if (bytes == null ||
          bytes.isEmpty ||
          result.statusCode < 200 ||
          result.statusCode >= 300) {
        return null;
      }
      final contentType =
          (result.contentType ?? result.headers['content-type'] ?? '')
              .split(';')
              .first
              .trim()
              .toLowerCase();
      if (!contentType.startsWith('image/')) return null;
      return LegadoImagePayload(bytes, contentType);
    } catch (_) {
      return null;
    }
  }
}

class _FetchedPage {
  const _FetchedPage(this.response, this.requestHeaders);

  final JsAjaxResponse response;
  final Map<String, String> requestHeaders;
}

// Defensive ceilings for source-authored pagination. They are far above the
// usual chapter/TOC lengths but bound a bad or hostile next-page cycle.
const int _maxTocPages = 50;
const int _maxContentPages = 30;

/// Header names are case-insensitive; a per-request header in a Legado URL
/// option replaces the source-level value rather than sending both.
Map<String, String> _mergeRequestHeaders(
  Map<String, String> base,
  Map<String, String> overrides,
) {
  final output = <String, String>{...base};
  overrides.forEach((name, value) {
    output.removeWhere((key, _) => key.toLowerCase() == name.toLowerCase());
    output[name] = value;
  });
  return output;
}

String _hexOfUtf8(String body) {
  final buf = StringBuffer();
  for (final b in utf8.encode(body)) {
    buf.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return buf.toString();
}

String _hexOfBytes(List<int> bytes) {
  final buf = StringBuffer();
  for (final b in bytes) {
    buf.write((b & 0xff).toRadixString(16).padLeft(2, '0'));
  }
  return buf.toString();
}
