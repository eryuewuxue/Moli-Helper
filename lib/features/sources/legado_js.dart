import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import '../../third_party/quickjs/js_eval_result.dart';
import '../../third_party/quickjs/quickjs_runtime2.dart';
import 'legado_crypto.dart';
import 'legado_js_bridge.dart';
import 'legado_js_files.dart';
import 'legado_js_host.dart';
import 'legado_js_prelude.dart';

export 'legado_js_host.dart'
    show LegadoDigest, LegadoJsBudget, LegadoJsCache, LegadoRsa;
export 'legado_js_bridge.dart'
    show
        JsAjaxCache,
        JsAjaxRequest,
        JsAjaxResponse,
        JsBrowserCache,
        JsBrowserHandler,
        JsBrowserRequest,
        JsBrowserResult,
        JsVerificationCache,
        JsVerificationHandler,
        JsVerificationRequest,
        NeedJsAjax,
        NeedJsBrowser,
        NeedJsVerification;

/// Raised when a Legado JS rule fails or exceeds the runtime budget.
class LegadoJsException implements Exception {
  LegadoJsException(this.message);
  final String message;
  @override
  String toString() => 'LegadoJsException: $message';
}

/// Binds an HTTP response as a Legado `StrResponse` wrapper instead of a
/// plain JSON map. `loginCheckJs` receives this binding as `result`, so both
/// legacy property access (`result.body`) and Legado methods
/// (`result.isSuccessful()`, `result.headers().get(...)`) work.
class LegadoJsResponseBinding {
  const LegadoJsResponseBinding(this.response);
  final JsAjaxResponse response;
}

/// Marks a JS binding that must behave like a Java/Kotlin Map (`.get`,
/// `.get()`, `.put`, `.containsKey` plus ordinary property access/JSON).
class JsJavaMap {
  const JsJavaMap(this.values);
  final Map<String, dynamic> values;
}

/// Small synchronous bridge between a Legado book source's JS and Dart.
///
/// Every call creates its own QuickJS runtime (the jsLib may declare globals
/// and state), installs the host functions the prelude expects, evaluates
/// [legadoJsPrelude] and the source's jsLib, then runs rule snippets.
/// Evaluation is synchronous; JS-issued HTTP (`java.ajax` etc.) goes
/// through the replay bridge in legado_js_bridge.dart: a cache miss
/// records a pending request, [eval] throws [NeedJsAjax] on the Dart
/// side (never through the FFI callback, and even if the rule's own
/// try/catch swallowed the sentinel), and the caller fetches and
/// replays the operation.
class LegadoJs {
  LegadoJs({
    required this.jsLib,
    required this.sourceKey,
    required this.readVariable,
    required this.writeVariable,
    this.ajaxCache,
    this.verificationCache,
    this.resolveAjaxUrl,
    this.ajaxBaseHeaders = const <String, String>{},
    this.ajaxBaseHeadersProvider,
    this.cookieGet,
    this.cookieSet,
    this.cookieRemove,
    this.readLoginInfo,
    this.writeLoginInfo,
    this.readLoginHeader,
    this.writeLoginHeader,
    this.browserCache,
    this.webViewCache,
    this.webViewUseCookieJar = true,
    this.readSourceValue,
    this.writeSourceValue,
    this.androidId,
    this.respondTimeMs = 0,
    this.ruleGetString,
    this.ruleGetStringList,
    this.ruleGetElements,
    this.ruleSetContent,
    this.chineseConvert,
    this.cookieReplace,
    this.cacheDirectoryProvider,
    this.onDebugLog,
    this.concurrentRate = '',
    this.onConcurrentRateChanged,
    this.sourceFields = const <String, dynamic>{},
    Map<String, String>? ruleVariables,
  }) : ruleVariables = ruleVariables ?? <String, String>{};

  final String jsLib;
  final String sourceKey;

  /// Sink for `java.log` / `console.*` lines drained after each
  /// successful eval (批次5 调试日志）.
  final void Function(String message)? onDebugLog;

  /// Source-declared `concurrentRate` text; JS may override it at
  /// runtime via `source.setConcurrentRate(...)` (Legado dynamic
  /// rate change), reported through [onConcurrentRateChanged] so
  /// the engine's limiter picks it up for subsequent requests.
  String concurrentRate;
  final void Function(String rate)? onConcurrentRateChanged;

  /// Read-only book-source fields exposed to JS as `source.*`
  /// properties (Legado Max / BaseSource entity fields). The engine
  /// passes a snapshot; scripts cannot write back through it.
  final Map<String, dynamic> sourceFields;

  /// Isolated file area behind the file JS APIs.
  late final LegadoJsFileStore fileStore = LegadoJsFileStore(
    sourceKey: sourceKey,
    rootProvider: cacheDirectoryProvider,
  );

  /// Response `loginCheckJs` / page rules are currently looking at,
  /// behind `java.getResponse()`; set by the engine per fetch.
  JsAjaxResponse? currentResponse;
  final String? Function() readVariable;
  final void Function(String value) writeVariable;

  /// Rule variables behind `@put:{...}` / `@get:key` and the JS
  /// `java.put(key, value)` / `java.get(key)` pair. The engine passes
  /// its own map so both spellings share one table (Legado keeps them
  /// in the same AnalyzeRule variableMap); direct callers get a
  /// private table.
  final Map<String, String> ruleVariables;

  /// Replay cache shared with the engine operation; null disables
  /// JS HTTP (ajax then throws a plain unsupported error into JS).
  final JsAjaxCache? ajaxCache;

  /// Replay cache for `java.getVerificationCode` captcha
  /// answers; null disables the prompt (JS then throws).
  final JsVerificationCache? verificationCache;
  final String Function(String url)? resolveAjaxUrl;
  final Map<String, String> ajaxBaseHeaders;

  /// Resolved source headers for JS-issued requests. When supplied it is read
  /// per call so dynamic header rules and freshly stored login headers apply
  /// to java.ajax/connect without recreating the JS runtime.
  final Map<String, String> Function()? ajaxBaseHeadersProvider;

  Map<String, String> get _baseHeaders =>
      ajaxBaseHeadersProvider?.call() ?? ajaxBaseHeaders;
  final String Function(String url)? cookieGet;
  final void Function(String url, String cookie)? cookieSet;
  final void Function(String url)? cookieRemove;

  /// Saved login form values as a JSON string (Legado
  /// source.getLoginInfo / putLoginInfo).
  final String? Function()? readLoginInfo;
  final void Function(String value)? writeLoginInfo;

  /// Login header JSON stored by `source.putLoginHeader` and read by
  /// `source.getLoginHeader` / `getLoginHeaderMap` (Legado BaseSource).
  final String? Function()? readLoginHeader;
  final void Function(String value)? writeLoginHeader;

  /// Replay cache for `java.startBrowserAwait` pages; null disables the
  /// built-in browser request (JS receives an unsupported error).
  final JsBrowserCache? browserCache;

  /// Replay cache for `java.webView` / `java.webViewGetSource` pages;
  /// null disables the WebView channel (JS receives an error).
  final JsWebViewCache? webViewCache;

  /// Whether WebView loads sync cookies with the source jar
  /// (the source's `enabledCookieJar`).
  final bool webViewUseCookieJar;

  /// Per-source key/value storage behind `source.get(key)` / `source.put`.
  final String Function(String key)? readSourceValue;
  final void Function(String key, String value)? writeSourceValue;

  /// Stable device identifier exposed as `java.androidId()`.
  final String Function()? androidId;

  /// Source-declared `respondTime`; widens the JS CPU budget
  /// (see [LegadoJsBudget.operationMs]).
  final int respondTimeMs;

  /// Full rule parsing behind `java.getString(rule, content, isUrl)`,
  /// `java.getStringList`, `java.getElements`/`getElement` and
  /// `java.setContent`. Wired by the engine, which owns the rule
  /// parser and the current content. Null (direct/test callers)
  /// leaves `java.getString` on the prelude JSONPath subset.
  final String Function(String rule, dynamic content, bool isUrl)?
  ruleGetString;
  final List<String> Function(String rule, dynamic content)? ruleGetStringList;
  final List<dynamic> Function(String rule, dynamic content)? ruleGetElements;
  final void Function(dynamic content, String? baseUrl)? ruleSetContent;

  /// `java.t2s` / `java.s2t` conversion (true = traditional to
  /// simplified). Null leaves the text unchanged.
  final String Function(String text, bool traditionalToSimplified)?
  chineseConvert;

  /// `java.replaceCookie(url, cookie)` / `cookie.replaceCookie`:
  /// replace every cookie for the URL. Null falls back to
  /// remove-then-set through [cookieRemove]/[cookieSet].
  final void Function(String url, String cookie)? cookieReplace;

  /// App-private directory for `cache.putFile`/`getFile`, resolved
  /// lazily because path_provider is async.
  final String? Function()? cacheDirectoryProvider;

  /// The `cache` object backing store (memory/disk/file + expiry).
  late final LegadoJsCache cache = LegadoJsCache(
    sourceKey: sourceKey,
    readValue: readSourceValue,
    writeValue: writeSourceValue,
    cacheDirectoryProvider: cacheDirectoryProvider,
  );

  /// Messages from java.toast / java.longToast during the last
  /// evaluations (login actions report results this way).
  final List<String> toastMessages = <String>[];

  /// The request/response loginCheckJs is currently checking, set
  /// by the engine so `java.getStrResponse()` can re-issue it.
  JsAjaxRequest? currentRequest;

  /// First ajax request recorded during the current evaluation.
  NeedJsAjax? _pendingAjax;

  /// First captcha request recorded during the current
  /// evaluation, same replay contract as [_pendingAjax].
  NeedJsVerification? _pendingVerification;

  /// First browser-page request recorded during the current evaluation.
  NeedJsBrowser? _pendingBrowser;

  /// First WebView-page request recorded during the current evaluation.
  NeedJsWebView? _pendingWebView;

  /// Header mutations applied through `java.getHeaderMap()` for the current
  /// request (used by loginCheckJs before `java.getStrResponse()`).
  final Map<String, String> _headerOverrides = <String, String>{};

  /// Previous values of `source.put(key, …)` writes made during the current
  /// [eval]. When an evaluation ends with a pending native request the pass
  /// is discarded and the operation replays, so those writes must not leak
  /// state into the replay (e.g. an auth-failure retry guard timestamp that
  /// would otherwise suppress the retry after the login browser closes).
  final Map<String, String> _sourceWriteJournal = <String, String>{};

  /// Previous [ruleVariables] values (null = absent) written through
  /// `java.put` during the current [eval]; rolled back with
  /// [_sourceWriteJournal] when the pass is discarded for a replay.
  final Map<String, String?> _ruleVariableJournal = <String, String?>{};

  /// Legacy name for the default operation budget. The effective
  /// budget widens with the source's `respondTime` and is hard-capped
  /// by [LegadoJsBudget.maxOperationMs]; see [operationTimeoutMs].
  static const int executionTimeoutMs = LegadoJsBudget.defaultOperationMs;

  /// QuickJS heap limit. Host-side decoded objects and Dart CPU work are not
  /// part of the JS heap, so this is a sandbox layer rather than an RPC cap.
  static const int memoryLimitBytes = 64 * 1024 * 1024;

  /// Cumulative synchronous-JS CPU budget for one guarded operation.
  int get operationTimeoutMs => LegadoJsBudget.operationMs(respondTimeMs);

  /// Separate budget for prelude + jsLib loading, never charged
  /// against [operationTimeoutMs]. The engine keeps this runtime
  /// alive across operations, so a loaded jsLib is evaluated once
  /// (the compile cache available without a QuickJS bytecode API).
  int get jsLibTimeoutMs => LegadoJsBudget.jsLibMs(utf8.encode(jsLib).length);

  String get _timeoutMessage =>
      '书源 JavaScript 执行超时（单次操作预算 ${operationTimeoutMs ~/ 1000} 秒）';

  QuickJsRuntime2? _rt;
  final Set<String> _boundNames = <String>{};

  // Several eval() calls (one per field/chapter) share this budget while the
  // engine is inside one public operation. Zero depth means direct callers
  // (unit tests, host setup) keep the per-evaluation QuickJS timeout.
  int _budgetDepth = 0;
  int _budgetRemainingMicros = LegadoJsBudget.defaultOperationMs * 1000;

  /// True while the runtime is opening (prelude + jsLib): those
  /// evaluations use [jsLibTimeoutMs] and do not charge the
  /// operation budget.
  bool _opening = false;

  /// Whether jsLib has finished loading in the current runtime.
  bool _jsLibLoaded = false;
  bool get jsLibLoaded => _jsLibLoaded;

  /// Re-entrancy depth of [eval]: `java.getString` with a JS rule
  /// re-enters [eval] from inside a host callback.
  int _evalCallDepth = 0;

  /// Nesting depth of host rule calls (`java.getString` etc.).
  int _ruleCallDepth = 0;

  /// Bindings of the outermost in-flight [eval], restored after a
  /// nested eval so the outer script keeps its `result`.
  Map<String, dynamic>? _outerBindings;

  /// Set by `java.refreshExplore()` inside a select action: the explore URL
  /// rule should be re-evaluated so the category list reflects new state.
  bool refreshExploreRequested = false;

  /// Set by `java.reLoginView([deltaUp])` / `java.reUiView([deltaUp])` inside
  /// a login action: the login panel re-evaluates its `loginUi` expression.
  bool reLoginViewRequested = false;

  /// `deltaUp` argument of the last `reLoginView`/`reUiView` call: true keeps
  /// existing row text and only rebuilds changed rows.
  bool reLoginViewDelta = false;

  /// Set by `java.upLoginData(map)` inside a login action: the panel mirrors
  /// the freshly written `source.getLoginInfo()` values.
  bool upLoginDataRequested = false;

  /// Set by `java.reGetBook()` / `java.refreshTocUrl()` inside an
  /// event/pay action: the detail page reloads info / TOC after.
  bool reGetBookRequested = false;
  bool refreshTocRequested = false;

  bool get isOpen => _rt != null;

  /// Share [operationTimeoutMs] of synchronous JavaScript CPU across
  /// all evaluations until the matching [endOperation].
  void beginOperation() {
    if (_budgetDepth == 0) {
      _budgetRemainingMicros = operationTimeoutMs * 1000;
      _rt?.setExecutionTimeout(LegadoJsBudget.singleEvalMs(operationTimeoutMs));
    }
    _budgetDepth++;
  }

  void endOperation() {
    if (_budgetDepth == 0) return;
    _budgetDepth--;
    if (_budgetDepth == 0) {
      _budgetRemainingMicros = operationTimeoutMs * 1000;
      _rt?.setExecutionTimeout(null);
    }
  }

  JsEvalResult _evaluate(String code) {
    final rt = _rt!;
    final budgeted = _budgetDepth > 0 && !_opening;
    // Only the outermost evaluation charges the budget: a nested
    // eval (java.getString with a JS rule) runs inside the outer
    // evaluation's wall time, so charging both would double-count.
    final charge = budgeted && _evalCallDepth <= 1;
    if (budgeted && _budgetRemainingMicros <= 0) {
      throw LegadoJsException(_timeoutMessage);
    }
    final int capMs;
    if (_opening) {
      capMs = jsLibTimeoutMs;
    } else if (budgeted) {
      capMs = LegadoJsBudget.singleEvalMs(
        (_budgetRemainingMicros + 999) ~/ 1000,
      );
    } else {
      capMs = LegadoJsBudget.singleEvalMs(operationTimeoutMs);
    }
    rt.setExecutionTimeout(capMs);
    // Local watch: a nested evaluation must not reset the outer
    // evaluation's elapsed time.
    final watch = Stopwatch()..start();
    late final JsEvalResult res;
    try {
      res = rt.evaluate(code);
    } finally {
      watch.stop();
      if (charge) {
        _budgetRemainingMicros -= watch.elapsedMicroseconds;
        if (_budgetRemainingMicros < 0) _budgetRemainingMicros = 0;
      }
    }
    final interrupted =
        res.isError && res.stringResult.toLowerCase().contains('interrupted');
    if (interrupted ||
        (budgeted && _budgetRemainingMicros <= 0 && res.isError)) {
      if (budgeted) _budgetRemainingMicros = 0;
      throw LegadoJsException(
        _opening
            ? '书源 jsLib 加载超时（预算 ${jsLibTimeoutMs ~/ 1000} 秒）'
            : _timeoutMessage,
      );
    }
    return res;
  }

  void _open() {
    if (_rt != null) return;
    final rt = QuickJsRuntime2(
      timeout: LegadoJsBudget.maxSingleEvalMs,
      memoryLimit: memoryLimitBytes,
    );
    _rt = rt;
    _opening = true;
    try {
      _openRuntime();
    } finally {
      _opening = false;
    }
  }

  void _openRuntime() {
    final setter = _evaluate('(name, fn) => { globalThis[name] = fn; }')
        .rawResult;
    if (setter is! JSInvokable) {
      throw LegadoJsException('QuickJS 宿主函数初始化失败');
    }
    setter.invoke([
      '__hostMd5Hex',
      (dynamic hex) {
        final s = hex as String;
        final input = <int>[
          for (var i = 0; i + 1 < s.length; i += 2)
            int.parse(s.substring(i, i + 2), radix: 16),
        ];
        return crypto.md5.convert(input).toString();
      },
    ]);
    setter.invoke([
      '__hostRsaDecrypt',
      (dynamic spkiB64, dynamic chunkB64) =>
          _rsaDecrypt(spkiB64 as String, chunkB64 as String),
    ]);
    setter.invoke([
      '__hostHmacHex',
      (dynamic algorithm, dynamic dataHex, dynamic keyHex) =>
          LegadoCrypto.hmacHex(
            '${algorithm ?? ''}',
            '${dataHex ?? ''}',
            '${keyHex ?? ''}',
          ),
    ]);
    setter.invoke([
      '__hostSymmetricCrypto',
      (
        dynamic transformation,
        dynamic key,
        dynamic encrypt,
        dynamic outputFormat,
        dynamic inputHex,
        dynamic ivHex,
      ) => LegadoCrypto.symmetric(
        '${transformation ?? ''}',
        '${key ?? ''}',
        encrypt == true,
        '${outputFormat ?? 'hex'}',
        '${inputHex ?? ''}',
        ivHex: '${ivHex ?? ''}',
      ),
    ]);
    setter.invoke([
      '__hostRsaSign',
      (dynamic pkcs8B64, dynamic message, dynamic algorithm) =>
          LegadoCrypto.rsaSignBase64(
            '${pkcs8B64 ?? ''}',
            '${message ?? ''}',
            algorithm == null || '$algorithm'.isEmpty
                ? 'SHA1WithRSA'
                : '$algorithm',
          ),
    ]);
    setter.invoke(['__hostGetVariable', () => readVariable() ?? '']);
    setter.invoke([
      '__hostSetVariable',
      (dynamic v) => writeVariable('${v ?? ''}'),
    ]);
    setter.invoke(['__hostAjax', (dynamic json) => _hostAjax('${json ?? ''}')]);
    setter.invoke([
      '__hostGetStrResponse',
      (dynamic url) => _hostGetStrResponse(url?.toString()),
    ]);
    setter.invoke([
      '__hostCookieGet',
      (dynamic url) => cookieGet?.call('${url ?? ''}') ?? '',
    ]);
    setter.invoke([
      '__hostCookieSet',
      (dynamic url, dynamic cookie) =>
          cookieSet?.call('${url ?? ''}', '${cookie ?? ''}'),
    ]);
    setter.invoke([
      '__hostCookieRemove',
      (dynamic url) => cookieRemove?.call('${url ?? ''}'),
    ]);
    setter.invoke(['__hostGetLoginInfo', () => readLoginInfo?.call() ?? '']);
    setter.invoke([
      '__hostPutLoginInfo',
      (dynamic v) => writeLoginInfo?.call('${v ?? ''}'),
    ]);
    setter.invoke([
      '__hostGetLoginHeader',
      () => readLoginHeader?.call() ?? '',
    ]);
    setter.invoke([
      '__hostPutLoginHeader',
      (dynamic v) => writeLoginHeader?.call('${v ?? ''}'),
    ]);
    setter.invoke([
      '__hostVerificationCode',
      (dynamic url) => _hostVerificationCode('${url ?? ''}'),
    ]);
    setter.invoke([
      '__hostStartBrowser',
      (dynamic json) => _hostStartBrowser('${json ?? ''}'),
    ]);
    setter.invoke([
      '__hostWebView',
      (dynamic json) => _hostWebView('${json ?? ''}'),
    ]);
    setter.invoke(['__hostAndroidId', () => androidId?.call() ?? '']);
    setter.invoke(['__hostSourceGet', (dynamic key) => _hostSourceGet(key)]);
    setter.invoke([
      '__hostSourcePut',
      (dynamic key, dynamic value) => _hostSourcePut(key, value),
    ]);
    setter.invoke([
      '__hostRuleVariableGet',
      (dynamic key) {
        final value = ruleVariableForJavaGet('${key ?? ''}');
        return jsonEncode({'hit': value != null, 'value': value ?? ''});
      },
    ]);
    setter.invoke([
      '__hostRuleVariablePut',
      (dynamic key, dynamic value) =>
          putRuleVariable('${key ?? ''}', '${value ?? ''}'),
    ]);
    setter.invoke(['__hostGetHeaderMap', () => _hostGetHeaderMap()]);
    setter.invoke([
      '__hostSetHeader',
      (dynamic name, dynamic value) =>
          _hostSetHeader('${name ?? ''}', '${value ?? ''}'),
    ]);
    setter.invoke([
      '__hostToast',
      (dynamic v) {
        final text = '${v ?? ''}'.trim();
        if (text.isNotEmpty) toastMessages.add(text);
      },
    ]);
    setter.invoke(['__hostRule', (dynamic json) => _hostRule('${json ?? ''}')]);
    setter.invoke([
      '__hostCache',
      (dynamic json) => _hostCache('${json ?? ''}'),
    ]);
    setter.invoke(['__hostFile', (dynamic json) => _hostFile('${json ?? ''}')]);
    setter.invoke([
      '__hostGetResponse',
      () {
        final response = currentResponse;
        return response == null ? '' : jsonEncode(response.toJson());
      },
    ]);
    setter.invoke([
      '__hostCurrentUrl',
      () => currentRequest?.url ?? currentResponse?.url ?? '',
    ]);
    setter.invoke([
      '__hostResolveUrl',
      (dynamic url) => (resolveAjaxUrl ?? (u) => u)('${url ?? ''}'),
    ]);
    setter.invoke(['__hostGetConcurrentRate', () => concurrentRate]);
    setter.invoke([
      '__hostSetConcurrentRate',
      (dynamic rate) {
        concurrentRate = '${rate ?? ''}'.trim();
        onConcurrentRateChanged?.call(concurrentRate);
      },
    ]);
    setter.invoke([
      '__hostDigest',
      (dynamic kind, dynamic algorithm, dynamic dataHex, dynamic keyHex) =>
          _hostDigest(
            '${kind ?? ''}',
            '${algorithm ?? ''}',
            '${dataHex ?? ''}',
            '${keyHex ?? ''}',
          ),
    ]);
    setter.invoke([
      '__hostTimeFormat',
      (dynamic ms, dynamic pattern) => legadoTimeFormat(
        ms is num ? ms.toInt() : int.tryParse('${ms ?? ''}') ?? 0,
        pattern == null || '$pattern'.isEmpty ? 'yyyy-MM-dd HH:mm' : '$pattern',
      ),
    ]);
    setter.invoke([
      '__hostHtmlFormat',
      (dynamic v) => legadoHtmlFormat('${v ?? ''}'),
    ]);
    setter.invoke([
      '__hostChineseConvert',
      (dynamic v, dynamic t2s) =>
          chineseConvert?.call('${v ?? ''}', t2s == true) ?? '${v ?? ''}',
    ]);
    setter.invoke([
      '__hostCookieReplace',
      (dynamic url, dynamic cookie) =>
          _hostCookieReplace('${url ?? ''}', '${cookie ?? ''}'),
    ]);
    setter.invoke([
      '__hostAsymmetricCrypto',
      (
        dynamic algorithm,
        dynamic privateKey,
        dynamic publicKey,
        dynamic encrypt,
        dynamic keyType,
        dynamic inputHex,
      ) => _hostAsymmetricCrypto(
        '${algorithm ?? ''}',
        '${privateKey ?? ''}',
        '${publicKey ?? ''}',
        encrypt == true,
        '${keyType ?? ''}',
        '${inputHex ?? ''}',
      ),
    ]);
    _runRaw(
      'globalThis.__moliRefreshExplore = false;'
      'globalThis.__moliReLoginView = false;'
      'globalThis.__moliReLoginDelta = false;'
      'globalThis.__moliUpLoginData = false;'
      'globalThis.__moliReGetBook = false;'
      'globalThis.__moliRefreshToc = false;'
      'globalThis.__moliRefreshJsLib = false;'
      'globalThis.__moliSourceKey = ${_jsJson(sourceKey)};'
      'globalThis.__moliSourceFields = ${_jsJson(sourceFields)};'
      'globalThis.__moliJsLibResources = ${_jsJson(_jsLibPlan.resources)};',
    );
    final pre = _runRaw(legadoJsPrelude);
    if (pre != null && pre['ok'] == false) {
      throw LegadoJsException('JS 兼容层失败: ${pre['error']}');
    }
    if (_jsLibPlan.cryptoJs == false) {
      // Structured bundle opted out of the built-in CryptoJS.
      _runRaw('delete globalThis.CryptoJS;');
    }
    if (_jsLibPlan.script.trim().isNotEmpty) {
      final lib = _runRaw(_jsLibPlan.script);
      final pending = _pendingAjax;
      if (pending != null) {
        // jsLib issued ajax at load time and aborted partway;
        // drop the runtime so the replay re-runs jsLib from the
        // top with the response cached.
        _pendingAjax = null;
        dispose();
        throw pending;
      }
      final pendingVerification = _pendingVerification;
      if (pendingVerification != null) {
        _pendingVerification = null;
        dispose();
        throw pendingVerification;
      }
      final pendingWebView = _pendingWebView;
      if (pendingWebView != null) {
        _pendingWebView = null;
        dispose();
        throw pendingWebView;
      }
      if (lib != null && lib['ok'] == false) {
        throw LegadoJsException('书源 jsLib 执行失败: ${lib['error']}');
      }
    }
    _jsLibLoaded = true;
  }

  /// Parsed jsLib: plain JS, a Legado Max structured bundle
  /// (`legado.js.library/1`), or a JSON name→script/URL mapping.
  late final _JsLibPlan _jsLibPlan = _parseJsLib(jsLib);

  static _JsLibPlan _parseJsLib(String raw) {
    final text = raw.trim();
    if (!text.startsWith('{')) return _JsLibPlan(script: raw);
    dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return _JsLibPlan(script: raw);
    }
    if (decoded is! Map) return _JsLibPlan(script: raw);
    final map = Map<String, dynamic>.from(decoded);
    if (map['format'] == 'legado.js.library/1') {
      if (utf8.encode(raw).length > 2 * 1024 * 1024) {
        throw LegadoJsException('书源 jsLib 包超过 2MB 上限');
      }
      final scripts = map['scripts'];
      final resources = map['resources'];
      final builtins = map['builtins'];
      return _JsLibPlan(
        script: scripts is List
            ? scripts.take(32).map((e) => e.toString()).join('\n;\n')
            : '',
        resources: resources is Map
            ? <String, String>{
                for (final e in resources.entries.take(64))
                  e.key.toString(): e.value.toString(),
              }
            : const <String, String>{},
        cryptoJs: builtins is List
            ? builtins.map((e) => e.toString()).contains('cryptoJS')
            : null,
      );
    }
    // JSON mapping form: {"name": "inline JS or https://…/lib.js"}.
    // Remote fragments ride java.cacheFile (guarded HTTP + cache +
    // replay); inline fragments evaluate directly. Only treat the
    // object as a mapping when every value is a string.
    if (map.isNotEmpty && map.values.every((v) => v is String)) {
      final buf = StringBuffer();
      for (final value in map.values.cast<String>()) {
        final v = value.trim();
        if (v.isEmpty) continue;
        if (v.startsWith('http://') || v.startsWith('https://')) {
          buf.writeln('(0, eval)(java.cacheFile(${jsonEncode(v)}));');
        } else {
          buf.writeln(v);
          buf.writeln(';');
        }
      }
      return _JsLibPlan(script: buf.toString());
    }
    return _JsLibPlan(script: raw);
  }

  Map<String, dynamic>? _runRaw(String code) {
    final res = _evaluate(code);
    if (res.isError) return {'ok': false, 'error': res.stringResult};
    return null;
  }

  String _jsJson(dynamic value) {
    final s = jsonEncode(value);
    return s.replaceAll('\u2028', '\\u2028').replaceAll('\u2029', '\\u2029');
  }

  void _bind(Map<String, dynamic>? bindings) {
    final names = <String>{..._boundNames, ...?bindings?.keys};
    final buf = StringBuffer();
    for (final name in names) {
      buf.write('globalThis[');
      buf.write(_jsJson(name));
      buf.write('] = ');
      final value = bindings != null && bindings.containsKey(name)
          ? bindings[name]
          : null;
      if (bindings != null && bindings.containsKey(name)) {
        if ((name == 'infoMap' || name == 'loginInfo') && value is Map) {
          buf.write('__moliMap(');
          buf.write(_jsJson(Map<String, dynamic>.from(value)));
          buf.write(')');
        } else {
          buf.write(_bindingLiteral(value));
        }
      } else {
        buf.write('undefined');
      }
      buf.write(';');
    }
    _boundNames.addAll(names);
    if (buf.isNotEmpty) {
      final r = _evaluate(buf.toString());
      if (r.isError) {
        throw LegadoJsException('绑定变量失败: ${r.stringResult}');
      }
    }
  }

  /// Wrap an HTTP response for `loginCheckJs` bindings. Pass the returned
  /// value as `'result': js.bindResponse(response)` to [eval].
  LegadoJsResponseBinding bindResponse(JsAjaxResponse response) =>
      LegadoJsResponseBinding(response);

  String _bindingLiteral(dynamic value) {
    if (value is JsJavaMap) {
      return '__moliMap(${_jsJson(value.values)})';
    }
    if (value is LegadoJsResponseBinding) {
      return '__moliStrResponse(${_jsJson(value.response.toJson())})';
    }
    if (value is JsAjaxResponse) {
      return '__moliStrResponse(${_jsJson(value.toJson())})';
    }
    if (value is Map) {
      final map = Map<String, dynamic>.from(value);
      // Backwards-compatible fallback for callers still binding the old
      // plain login-check result. Only response-shaped maps are wrapped.
      if (map['body'] is String &&
          (map.containsKey('code') || map.containsKey('statusCode')) &&
          map.containsKey('headers') &&
          (map.containsKey('url') || map.containsKey('statusCode'))) {
        return '__moliStrResponse(${_jsJson(map)})';
      }
    }
    return _jsJson(value);
  }

  /// Host side of java.ajax/connect/post/head/ajaxAll. Returns the
  /// body string for `ajax`, a JSON response object for the rest,
  /// or a sentinel marker for pending/failed requests. Never
  /// throws: a Dart exception must not unwind through QuickJS.
  String _hostAjax(String json) {
    try {
      final cache = ajaxCache;
      if (cache == null) {
        return '$jsAjaxErrorMarker此版本暂不支持在 JS 中使用 java.ajax';
      }
      final args = jsonDecode(json);
      if (args is! Map) return '${jsAjaxErrorMarker}java.ajax 参数不正确';
      final kind = (args['kind'] ?? 'ajax').toString();
      final request = parseJsAjaxRequest(
        kind: kind,
        urlArg: args['url'],
        optionsArg: args['options'],
        bodyArg: args['body'],
        timeoutArg: args['timeout'],
        resolveUrl: resolveAjaxUrl ?? (u) => u,
        baseHeaders: _baseHeaders,
      );
      return _ajaxResult(kind, request);
    } catch (e) {
      return '$jsAjaxErrorMarker$e';
    }
  }

  String _hostGetStrResponse(String? url) {
    try {
      final cache = ajaxCache;
      if (cache == null) {
        return jsonEncode({'__moliError': '此版本暂不支持 java.getStrResponse'});
      }
      final JsAjaxRequest request;
      if (url != null && url.trim().isNotEmpty) {
        request = parseJsAjaxRequest(
          kind: 'connect',
          urlArg: url,
          resolveUrl: resolveAjaxUrl ?? (u) => u,
          baseHeaders: _baseHeaders,
        );
      } else {
        final current = currentRequest;
        if (current == null) {
          return jsonEncode({'__moliError': 'java.getStrResponse 没有当前请求可重发'});
        }
        // Re-issue the checked request (now with any cookie or header
        // loginCheckJs just set); kind keeps it cache-distinct from the
        // original page fetch.
        final mergedHeaders = <String, String>{...current.headers};
        _headerOverrides.forEach((name, value) {
          mergedHeaders.removeWhere(
            (key, _) => key.toLowerCase() == name.toLowerCase(),
          );
          mergedHeaders[name] = value;
        });
        request = current.copyWith(kind: 'refetch', headers: mergedHeaders);
      }
      return _ajaxResult('connect', request);
    } catch (e) {
      return jsonEncode({'__moliError': '$e'});
    }
  }

  String _ajaxResult(String kind, JsAjaxRequest request) {
    final cache = ajaxCache!;
    try {
      final response = cache.lookup(request);
      if (kind == 'ajax') return response.body;
      return jsonEncode(<String, dynamic>{
        ...response.toJson(),
        'method': request.method,
      });
    } on NeedJsAjax catch (need) {
      _pendingAjax ??= need;
      if (kind == 'ajax') return jsAjaxPendingMarker;
      return jsonEncode({
        '__moliPending': true,
        'body': '',
        'url': request.url,
        'code': 0,
        'statusCode': 0,
        'headers': <String, String>{},
        'headerValues': <String, List<String>>{},
        'message': '',
        'callTime': 0,
        'method': request.method,
      });
    } on JsAjaxFetchException catch (e) {
      if (const <String>{'ajax', 'get', 'post', 'head'}.contains(kind)) {
        return '$jsAjaxErrorMarker${e.message}';
      }
      // Legado's java.connect catches request exceptions and returns
      // `StrResponse(analyzeUrl.url, stackTrace)`: a body carrying the error
      // with synthesized code 200/message OK. getStrResponse currently goes
      // through this branch too and therefore also yields that response.
      return jsonEncode(<String, dynamic>{
        'url': request.url,
        'code': 200,
        'statusCode': 200,
        'body': e.message,
        'headers': <String, String>{},
        'headerValues': <String, List<String>>{},
        'message': 'OK',
        'reasonPhrase': 'OK',
        'callTime': 0,
        'elapsedMilliseconds': 0,
      });
    }
  }

  /// Host side of java.startBrowser / startBrowserAwait. Never throws
  /// through the FFI callback; misses record a pending browser request
  /// that [eval] turns into [NeedJsBrowser] after the script unwinds.
  String _hostStartBrowser(String json) {
    try {
      final cache = browserCache;
      if (cache == null) {
        return '$jsAjaxErrorMarker此版本暂不支持书源内置浏览器';
      }
      final args = jsonDecode(json);
      if (args is! Map) return '$jsAjaxErrorMarker java.startBrowser 参数不正确';
      final request = JsBrowserRequest(
        url: (args['url'] ?? '').toString().trim(),
        title: (args['title'] ?? '').toString(),
        awaitResult: args['awaitResult'] == true,
      );
      if (request.url.isEmpty) {
        return '$jsAjaxErrorMarker浏览器地址为空';
      }
      try {
        return cache.lookup(request);
      } on NeedJsBrowser catch (need) {
        _pendingBrowser ??= need;
        return jsBrowserPendingMarker;
      }
    } on JsAjaxFetchException catch (e) {
      return '$jsAjaxErrorMarker${e.message}';
    } catch (e) {
      return '$jsAjaxErrorMarker$e';
    }
  }

  /// Host side of java.webView / java.webViewGetSource. Never
  /// throws through the FFI callback; a cache miss records a
  /// pending WebView request that [eval] turns into
  /// [NeedJsWebView] after the script unwinds.
  String _hostWebView(String json) {
    try {
      final cache = webViewCache;
      if (cache == null) {
        return '$jsAjaxErrorMarker此版本暂不支持书源内置浏览器加载';
      }
      final args = jsonDecode(json);
      if (args is! Map) return '$jsAjaxErrorMarker java.webView 参数不正确';
      String? text(dynamic value) {
        if (value == null) return null;
        final t = value.toString();
        return t.isEmpty ? null : t;
      }

      var html = text(args['html']);
      var url = text(args['url'])?.trim() ?? '';
      // Tolerate the one-argument spelling java.webView(url).
      if (url.isEmpty &&
          html != null &&
          (html.startsWith('http://') || html.startsWith('https://'))) {
        url = html;
        html = null;
      }
      if (url.isNotEmpty) {
        url = (resolveAjaxUrl ?? (u) => u)(url);
      }
      if (html == null && url.isEmpty) {
        return '$jsAjaxErrorMarker java.webView 地址为空';
      }
      final delayRaw = args['delayTime'];
      final delayMs = delayRaw is num
          ? delayRaw.toInt()
          : int.tryParse('${delayRaw ?? ''}');
      final request = JsWebViewRequest(
        html: html,
        url: url,
        js: text(args['js']),
        sourceRegex: text(args['sourceRegex']),
        overrideUrlRegex: text(args['overrideUrlRegex']),
        delayMs: delayMs != null && delayMs > 0 ? delayMs : null,
        headers: _baseHeaders,
        useCookieJar: webViewUseCookieJar,
      );
      try {
        return cache.lookup(request);
      } on NeedJsWebView catch (need) {
        _pendingWebView ??= need;
        return jsWebViewPendingMarker;
      }
    } on JsAjaxFetchException catch (e) {
      return '$jsAjaxErrorMarker${e.message}';
    } catch (e) {
      return '$jsAjaxErrorMarker$e';
    }
  }

  String _hostSourceGet(dynamic key) {
    try {
      return readSourceValue?.call('${key ?? ''}') ?? '';
    } catch (_) {
      return '';
    }
  }

  String _hostSourcePut(dynamic key, dynamic value) {
    final name = '${key ?? ''}';
    try {
      if (!_sourceWriteJournal.containsKey(name)) {
        _sourceWriteJournal[name] = readSourceValue?.call(name) ?? '';
      }
      writeSourceValue?.call(name, '${value ?? ''}');
    } catch (_) {}
    return '${value ?? ''}';
  }

  /// Restores `source.put` values recorded during an evaluation that ended
  /// with a pending request (the view is rolled back for the replay pass).
  void _rollbackSourceWrites() {
    if (_sourceWriteJournal.isEmpty) return;
    final entries = _sourceWriteJournal.entries.toList(growable: false);
    _sourceWriteJournal.clear();
    for (final entry in entries) {
      try {
        writeSourceValue?.call(entry.key, entry.value);
      } catch (_) {}
    }
  }

  /// Whether a single `java.get(arg)` argument reads as an HTTP URL
  /// rather than a rule-variable key. Legado overloads `java.get`:
  /// `get(key)` reads the AnalyzeRule variableMap while
  /// `get(url, headers)` issues an HTTP GET, and sources also call the
  /// one-argument HTTP form, so the argument shape decides. Anything
  /// with a scheme, a leading `/`/`./`/`../`, or a path/query/fragment
  /// separator is a URL; a bare key (`bid`) is not.
  static bool isJavaGetUrl(String arg) {
    final s = arg.trim();
    if (s.isEmpty) return false;
    if (RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*:').hasMatch(s)) return true;
    if (s.startsWith('/') || s.startsWith('./') || s.startsWith('../')) {
      return true;
    }
    return s.contains('/') || s.contains('?') || s.contains('#');
  }

  /// The rule variable a one-argument `java.get(arg)` should return,
  /// or null when the call must fall through to HTTP GET: the argument
  /// is URL-shaped, or no variable by that name exists (a relative URL
  /// without separators still fetches, as before).
  String? ruleVariableForJavaGet(String arg) {
    if (isJavaGetUrl(arg)) return null;
    final key = arg.trim();
    return ruleVariables.containsKey(key) ? ruleVariables[key] : null;
  }

  /// Host side of `java.put(key, value)`: writes the shared rule
  /// variable table (readable by `@get:key`), journalled for replay
  /// rollback like `source.put`. Returns the stored value.
  String putRuleVariable(String key, String value) {
    if (!_ruleVariableJournal.containsKey(key)) {
      _ruleVariableJournal[key] = ruleVariables[key];
    }
    ruleVariables[key] = value;
    return value;
  }

  void _rollbackRuleVariables() {
    if (_ruleVariableJournal.isEmpty) return;
    final entries = _ruleVariableJournal.entries.toList(growable: false);
    _ruleVariableJournal.clear();
    for (final entry in entries) {
      if (entry.value == null) {
        ruleVariables.remove(entry.key);
      } else {
        ruleVariables[entry.key] = entry.value!;
      }
    }
  }

  String _hostGetHeaderMap() {
    final merged = <String, String>{};
    final base = currentRequest?.headers ?? _baseHeaders;
    merged.addAll(base);
    merged.addAll(_headerOverrides);
    try {
      return jsonEncode(merged);
    } catch (_) {
      return '{}';
    }
  }

  void _hostSetHeader(String name, String value) {
    final key = name.trim();
    if (key.isEmpty) return;
    _headerOverrides.removeWhere(
      (existing, _) => existing.toLowerCase() == key.toLowerCase(),
    );
    _headerOverrides[key] = value;
  }

  /// Host side of java.getVerificationCode(imageUrl). Returns
  /// the user-typed code, an empty sentinel while the prompt is
  /// pending (discarded by the replay loop), or an error marker
  /// the prelude turns into a JS throw (including user cancel).
  /// Never throws through the QuickJS FFI callback.
  String _hostVerificationCode(String rawUrl) {
    try {
      final cache = verificationCache;
      if (cache == null) {
        return '$jsAjaxErrorMarker当前环境无法显示图形验证码弹窗';
      }
      final url = (resolveAjaxUrl ?? (u) => u)(rawUrl.trim());
      if (url.isEmpty) {
        return '$jsAjaxErrorMarker图形验证码图片地址为空';
      }
      return cache.lookup(JsVerificationRequest(imageUrl: url));
    } on NeedJsVerification catch (need) {
      _pendingVerification ??= need;
      return jsAjaxPendingMarker;
    } on JsAjaxFetchException catch (e) {
      return '$jsAjaxErrorMarker${e.message}';
    } catch (e) {
      return '$jsAjaxErrorMarker$e';
    }
  }

  /// Host side of `java.getString` / `getStringList` / `getElements` /
  /// `getElement` / `setContent`: full rule parsing in the engine.
  /// Returns a JSON envelope; never throws through the FFI callback.
  /// A nested rule that issues ajax records the pending request so
  /// the outer evaluation is discarded and replayed, exactly like a
  /// direct `java.ajax` call.
  String _hostRule(String json) {
    try {
      final args = jsonDecode(json);
      if (args is! Map) return jsonEncode({'ok': false, 'error': '参数不正确'});
      final kind = '${args['kind'] ?? ''}';
      final rule = '${args['rule'] ?? ''}';
      dynamic content = args['hasContent'] == true ? args['content'] : null;
      if (content is Map && content['__moliElement'] == true) {
        content = '${content['html'] ?? ''}';
      }
      if (_ruleCallDepth >= 8) {
        return jsonEncode({'ok': false, 'error': 'java.getString 嵌套过深'});
      }
      _ruleCallDepth++;
      try {
        final dynamic value = switch (kind) {
          'getString' => ruleGetString?.call(
            rule,
            content,
            args['isUrl'] == true,
          ),
          'getStringList' => ruleGetStringList?.call(rule, content),
          'getElements' => ruleGetElements?.call(rule, content),
          'getElement' => () {
            final all = ruleGetElements?.call(rule, content);
            return (all == null || all.isEmpty) ? null : all.first;
          }(),
          'setContent' => () {
            ruleSetContent?.call(
              content,
              args['baseUrl'] == null ? null : '${args['baseUrl']}',
            );
            return true;
          }(),
          _ => null,
        };
        if (value == null &&
            kind != 'getElement' &&
            (ruleGetString == null && ruleGetElements == null)) {
          return jsonEncode({'ok': false, 'error': '__moliNoRuleHost'});
        }
        return jsonEncode({'ok': true, 'value': value});
      } finally {
        _ruleCallDepth--;
      }
    } on NeedJsAjax catch (need) {
      _pendingAjax ??= need;
      return jsonEncode({'ok': false, 'error': '__moliPending'});
    } on NeedJsVerification catch (need) {
      _pendingVerification ??= need;
      return jsonEncode({'ok': false, 'error': '__moliPending'});
    } on NeedJsBrowser catch (need) {
      _pendingBrowser ??= need;
      return jsonEncode({'ok': false, 'error': '__moliPending'});
    } on NeedJsWebView catch (need) {
      _pendingWebView ??= need;
      return jsonEncode({'ok': false, 'error': '__moliPending'});
    } catch (e) {
      return jsonEncode({'ok': false, 'error': '$e'});
    }
  }

  /// Host side of the `cache` object. Returns the value, or an
  /// error marker the prelude turns into a JS throw.
  String _hostCache(String json) {
    try {
      final args = jsonDecode(json);
      if (args is! Map) return '${jsAjaxErrorMarker}cache 参数不正确';
      final op = '${args['op'] ?? ''}';
      final key = '${args['key'] ?? ''}';
      final value = '${args['value'] ?? ''}';
      final saveTime = args['saveTime'] is num
          ? (args['saveTime'] as num).toInt()
          : int.tryParse('${args['saveTime'] ?? ''}') ?? 0;
      return switch (op) {
        'get' => cache.get(key),
        'put' => cache.put(key, value, saveTime),
        'remove' => () {
          cache.remove(key);
          return '';
        }(),
        'getMemory' => cache.getMemory(key),
        'putMemory' => cache.putMemory(key, value, saveTime),
        'removeMemory' => () {
          cache.removeMemory(key);
          return '';
        }(),
        'getFile' => cache.getFile(key),
        'putFile' => cache.putFile(key, value, saveTime),
        'deleteFile' => () {
          cache.deleteFile(key);
          return '';
        }(),
        _ => '${jsAjaxErrorMarker}cache 不支持的操作 $op',
      };
    } catch (e) {
      return '$jsAjaxErrorMarker$e';
    }
  }

  /// Host side of the file JS APIs. Returns a JSON envelope
  /// `{ok, value}` / `{ok:false, error}`; never throws through FFI.
  /// Binary payloads travel as hex (downloadFile/getZipStringContent
  /// fetch through the ajax replay bridge in the prelude first).
  String _hostFile(String json) {
    try {
      final args = jsonDecode(json);
      if (args is! Map) {
        return jsonEncode({'ok': false, 'error': '文件参数不正确'});
      }
      final op = '${args['op'] ?? ''}';
      final path = '${args['path'] ?? ''}';
      List<int> hexBytes(String hex) {
        final clean = hex.replaceAll(RegExp(r'[^0-9a-fA-F]'), '');
        return <int>[
          for (var i = 0; i + 1 < clean.length; i += 2)
            int.parse(clean.substring(i, i + 2), radix: 16),
        ];
      }

      String bytesHex(List<int> bytes) =>
          bytes.map((b) => (b & 0xff).toRadixString(16).padLeft(2, '0')).join();
      final dynamic value = switch (op) {
        'getFile' => fileStore.getFilePath(path),
        'readFile' => () {
          final bytes = fileStore.readBytes(path);
          return bytes == null ? null : bytesHex(bytes);
        }(),
        'readTxtFile' => fileStore.readText(path, '${args['charset'] ?? ''}'),
        'deleteFile' => fileStore.delete(path),
        'writeFile' => fileStore.writeBytes(
          path,
          hexBytes('${args['hex'] ?? ''}'),
        ),
        'downloadFile' => fileStore.writeBytes(
          LegadoJsFileStore.downloadFileName('${args['url'] ?? ''}'),
          hexBytes('${args['hex'] ?? ''}'),
        ),
        'unzipFile' => fileStore.unzip(path),
        'zipString' => () {
          final entry = '${args['entry'] ?? ''}';
          final hex = '${args['hex'] ?? ''}';
          if (hex.isNotEmpty) {
            return LegadoJsFileStore.zipEntryText(hexBytes(hex), entry);
          }
          final bytes = fileStore.readBytes(path);
          if (bytes == null) return '';
          return LegadoJsFileStore.zipEntryText(bytes, entry);
        }(),
        'txtInFolder' => fileStore.txtInFolder(path),
        _ => throw LegadoJsFileException('不支持的文件操作 $op'),
      };
      return jsonEncode({'ok': true, 'value': value});
    } on LegadoJsFileException catch (e) {
      return jsonEncode({'ok': false, 'error': e.message});
    } catch (e) {
      return jsonEncode({'ok': false, 'error': '书源文件操作失败：$e'});
    }
  }

  String _hostDigest(
    String kind,
    String algorithm,
    String dataHex,
    String keyHex,
  ) {
    try {
      List<int> hexBytes(String hex) => [
        for (var i = 0; i + 1 < hex.length; i += 2)
          int.parse(hex.substring(i, i + 2), radix: 16),
      ];
      final data = hexBytes(dataHex);
      return switch (kind) {
        'hex' => LegadoDigest.digestHex(algorithm, data),
        'base64' => LegadoDigest.digestBase64(algorithm, data),
        'hmacBase64' => LegadoDigest.hmacBase64(
          algorithm,
          data,
          hexBytes(keyHex),
        ),
        _ => '${jsAjaxErrorMarker}digest 不支持的操作 $kind',
      };
    } catch (e) {
      return '$jsAjaxErrorMarker$e';
    }
  }

  void _hostCookieReplace(String url, String cookie) {
    try {
      final replace = cookieReplace;
      if (replace != null) {
        replace(url, cookie);
      } else {
        cookieRemove?.call(url);
        if (cookie.trim().isNotEmpty) cookieSet?.call(url, cookie);
      }
    } catch (_) {}
  }

  /// Host side of `java.createAsymmetricCrypto` (RSA only): raw
  /// bytes travel as hex, the prelude formats hex/base64/string.
  String _hostAsymmetricCrypto(
    String algorithm,
    String privateKey,
    String publicKey,
    bool encrypt,
    String keyType,
    String inputHex,
  ) {
    try {
      final name = algorithm.toUpperCase().split('/').first.trim();
      if (name.isNotEmpty && name != 'RSA') {
        return '${jsAjaxErrorMarker}createAsymmetricCrypto 暂只支持 RSA，不支持 $algorithm';
      }
      final input = <int>[
        for (var i = 0; i + 1 < inputHex.length; i += 2)
          int.parse(inputHex.substring(i, i + 2), radix: 16),
      ];
      final out = LegadoRsa.crypt(
        encrypt: encrypt,
        keyType: keyType,
        privateKeyBase64: privateKey,
        publicKeyBase64: publicKey,
        input: input,
      );
      return out.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    } catch (e) {
      return '$jsAjaxErrorMarker$e';
    }
  }

  /// Evaluate a rule snippet, returning the script completion value.
  ///
  /// Throws [NeedJsAjax] if the snippet issued an ajax request
  /// with no cached response yet; the caller fetches it and
  /// replays the operation.
  dynamic eval(String code, {Map<String, dynamic>? bindings}) {
    final outermost = _evalCallDepth == 0;
    _evalCallDepth++;
    try {
      return _evalInner(code, bindings: bindings, outermost: outermost);
    } finally {
      _evalCallDepth--;
      if (!outermost && _outerBindings != null && _rt != null) {
        // A nested eval (java.getString with a JS rule) rebound
        // `result` & friends; restore the outer script's bindings.
        try {
          _bind(_outerBindings);
        } catch (_) {}
      }
    }
  }

  dynamic _evalInner(
    String code, {
    Map<String, dynamic>? bindings,
    required bool outermost,
  }) {
    if (outermost) {
      _pendingAjax = null;
      _pendingVerification = null;
      _pendingBrowser = null;
      _pendingWebView = null;
      _headerOverrides.clear();
      _sourceWriteJournal.clear();
      _ruleVariableJournal.clear();
      cache.beginJournal();
      _outerBindings = bindings;
      // setContent state is per-evaluation (Legado builds a fresh
      // AnalyzeRule per field); never leak it into the next snippet.
      try {
        ruleSetContent?.call(null, null);
      } catch (_) {}
    }
    try {
      _open();
    } catch (e) {
      if (outermost &&
          (e is NeedJsAjax ||
              e is NeedJsVerification ||
              e is NeedJsBrowser ||
              e is NeedJsWebView)) {
        _rollbackSourceWrites();
        _rollbackRuleVariables();
        cache.rollbackJournal();
      }
      rethrow;
    }
    _bind(bindings);
    if (outermost) {
      reLoginViewRequested = false;
      reLoginViewDelta = false;
      upLoginDataRequested = false;
      reGetBookRequested = false;
      refreshTocRequested = false;
    }
    final contentReset = outermost
        ? 'globalThis.__moliContentSet = false; globalThis.__moliContent = undefined; '
        : '';
    final wrapped =
        '$contentReset'
        'globalThis.__moliReLoginView = false; globalThis.__moliReLoginDelta = false; globalThis.__moliUpLoginData = false; globalThis.__moliReGetBook = false; globalThis.__moliRefreshToc = false; '
        '(function(){ try { var __moliV = (0, eval)(${_jsJson(code)}); '
        'if (__moliV instanceof String || (typeof __moliJavaString !== "undefined" && __moliV instanceof __moliJavaString)) __moliV = String(__moliV); '
        'return JSON.stringify({ok:true, value: (__moliV === undefined ? null : __moliV)}, function(k, v){ return typeof v === "bigint" ? v.toString() : v; }); '
        '} catch (e) { return JSON.stringify({ok:false, error: String((e && e.message) || e) + "\\n" + String((e && e.stack) || "")}); } })()';
    final res = _evaluate(wrapped);
    if (!outermost) {
      // Pending requests recorded by the nested pass belong to the
      // outer evaluation, which discards and replays the operation.
      if (res.isError) throw LegadoJsException(res.stringResult);
      final rawNested = res.rawResult;
      if (rawNested is! String) {
        throw LegadoJsException('JS 返回了无法解析的结果');
      }
      final decodedNested = jsonDecode(rawNested);
      if (decodedNested is Map && decodedNested['ok'] == false) {
        throw LegadoJsException('${decodedNested['error']}');
      }
      return (decodedNested as Map)['value'];
    }
    final pending = _pendingAjax;
    _pendingAjax = null;
    if (pending != null) {
      _rollbackSourceWrites();
      _rollbackRuleVariables();
      cache.rollbackJournal();
      throw pending;
    }
    final pendingVerification = _pendingVerification;
    _pendingVerification = null;
    if (pendingVerification != null) {
      _rollbackSourceWrites();
      _rollbackRuleVariables();
      cache.rollbackJournal();
      throw pendingVerification;
    }
    final pendingBrowser = _pendingBrowser;
    _pendingBrowser = null;
    if (pendingBrowser != null) {
      _rollbackSourceWrites();
      _rollbackRuleVariables();
      cache.rollbackJournal();
      throw pendingBrowser;
    }
    final pendingWebView = _pendingWebView;
    _pendingWebView = null;
    if (pendingWebView != null) {
      _rollbackSourceWrites();
      _rollbackRuleVariables();
      cache.rollbackJournal();
      throw pendingWebView;
    }
    _sourceWriteJournal.clear();
    _ruleVariableJournal.clear();
    cache.commitJournal();
    if (res.isError) {
      throw LegadoJsException(res.stringResult);
    }
    final raw = res.rawResult;
    if (raw is! String) {
      throw LegadoJsException('JS 返回了无法解析的结果');
    }
    final decoded = jsonDecode(raw);
    if (decoded is Map && decoded['ok'] == false) {
      throw LegadoJsException('${decoded['error']}');
    }
    if (_rt != null) {
      _drainDebugLogs();
      final flag = _evaluate('globalThis.__moliRefreshExplore === true');
      if (flag.rawResult == true) refreshExploreRequested = true;
      final loginFlag = _evaluate(
        'JSON.stringify([globalThis.__moliReLoginView === true, '
        'globalThis.__moliReLoginDelta === true, '
        'globalThis.__moliUpLoginData === true, '
        'globalThis.__moliReGetBook === true, '
        'globalThis.__moliRefreshToc === true, '
        'globalThis.__moliRefreshJsLib === true])',
      );
      final loginRaw = loginFlag.rawResult;
      if (loginRaw is String) {
        try {
          final flags = jsonDecode(loginRaw);
          if (flags is List && flags.length >= 3) {
            if (flags[0] == true) reLoginViewRequested = true;
            if (flags[1] == true) reLoginViewDelta = true;
            if (flags[2] == true) upLoginDataRequested = true;
            if (flags.length > 3 && flags[3] == true) {
              reGetBookRequested = true;
            }
            if (flags.length > 4 && flags[4] == true) {
              refreshTocRequested = true;
            }
            if (flags.length > 5 && flags[5] == true) {
              // source.refreshJSLib(): drop the runtime so the next
              // eval reloads prelude + jsLib from scratch.
              dispose();
            }
          }
        } catch (_) {}
      }
    }
    return (decoded as Map)['value'];
  }

  void _drainDebugLogs() {
    final sink = onDebugLog;
    if (sink == null || _rt == null) return;
    try {
      final res = _evaluate(
        'JSON.stringify((globalThis.__moliDebugLogs || []).splice(0))',
      );
      final raw = res.rawResult;
      if (raw is String && raw.length > 2) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final line in decoded) {
            sink(line.toString());
          }
        }
      }
    } catch (_) {
      // Debug logging must never fail a rule evaluation.
    }
  }

  void dispose() {
    final rt = _rt;
    _rt = null;
    _jsLibLoaded = false;
    if (rt == null) return;
    try {
      rt.dispose();
    } catch (_) {
      // A reference-leak complaint from QuickJS must never fail a request.
    }
  }

  // ---- RSA (RSA/ECB/PKCS1Padding public-key decryption) ----
  static String _rsaDecrypt(String spkiB64, String chunkB64) {
    final spki = base64Decode(spkiB64);
    final (n, e) = _parseRsaPublicKey(spki);
    final chunk = base64Decode(chunkB64);
    final k = (n.bitLength + 7) ~/ 8;
    final c = _bytesToBigInt(chunk);
    if (c >= n) throw LegadoJsException('RSA 密文超出模数范围');
    final m = c.modPow(e, n);
    var hex = m.toRadixString(16);
    if (hex.length > k * 2) hex = hex.substring(hex.length - k * 2);
    hex = hex.padLeft(k * 2, '0');
    final bytes = Uint8List(k);
    for (var i = 0; i < k; i++) {
      bytes[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    // PKCS#1 v1.5 block types. A public-key "decrypt" (the reverse RSA
    // convention some Legado sources use) produces type 1 padding: 00 01 FF…FF 00 M.
    // Ordinary private-key decryption produces type 2: 00 02 non-zero PS 00 M.
    final blockType = bytes.length > 1 ? bytes[1] : -1;
    if (bytes.length < 11 ||
        bytes[0] != 0x00 ||
        (blockType != 0x01 && blockType != 0x02)) {
      throw LegadoJsException('RSA 解密填充无效');
    }
    var sep = -1;
    for (var i = 2; i < bytes.length; i++) {
      if (bytes[i] == 0) {
        sep = i;
        break;
      }
    }
    if (sep < 10) throw LegadoJsException('RSA 解密填充缺少分隔符');
    if (blockType == 0x01) {
      for (var i = 2; i < sep; i++) {
        if (bytes[i] != 0xff) throw LegadoJsException('RSA 解密填充无效');
      }
    }
    // Cipher.doFinal returns bytes, not text.  A single UTF-8 character can
    // straddle two RSA blocks; decoding each chunk here would insert U+FFFD.
    // Return a lossless hex transport and let the prelude accumulate all
    // chunks before java.lang.String(..., 'UTF-8') decodes them together.
    final plain = bytes.sublist(sep + 1);
    final hexOut = StringBuffer();
    for (final byte in plain) {
      hexOut.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return hexOut.toString();
  }

  static BigInt _bytesToBigInt(List<int> b) {
    var r = BigInt.zero;
    for (final x in b) {
      r = (r << 8) | BigInt.from(x & 0xff);
    }
    return r;
  }

  static (BigInt, BigInt) _parseRsaPublicKey(Uint8List der) {
    var i = 0;
    int readTag() => der[i++];
    int readLen() {
      var len = der[i++];
      if (len & 0x80 != 0) {
        final n = len & 0x7f;
        len = 0;
        for (var k = 0; k < n; k++) {
          len = (len << 8) | der[i++];
        }
      }
      return len;
    }

    // Outer SEQUENCE { algorithm, BIT STRING }
    if (readTag() != 0x30) throw LegadoJsException('RSA 公钥格式错误');
    readLen();
    // algorithm SEQUENCE: skip its content
    readTag();
    final algLen = readLen();
    i += algLen;
    // BIT STRING: unused-bits byte then RSAPublicKey SEQUENCE
    if (readTag() != 0x03) throw LegadoJsException('RSA 公钥格式错误');
    readLen();
    i++; // unused bits = 0
    if (readTag() != 0x30) throw LegadoJsException('RSA 公钥格式错误');
    readLen();
    if (readTag() != 0x02) throw LegadoJsException('RSA 模数缺失');
    final nLen = readLen();
    final nBytes = der.sublist(i, i + nLen);
    i += nLen;
    if (readTag() != 0x02) throw LegadoJsException('RSA 指数缺失');
    final eLen = readLen();
    final eBytes = der.sublist(i, i + eLen);
    return (_bytesToBigInt(nBytes), _bytesToBigInt(eBytes));
  }
}

/// Result of parsing a source jsLib (plain / bundle / mapping).
class _JsLibPlan {
  const _JsLibPlan({
    required this.script,
    this.resources = const <String, String>{},
    this.cryptoJs,
  });

  final String script;
  final Map<String, String> resources;

  /// Bundle `builtins` opt-in for CryptoJS; null = default (on).
  final bool? cryptoJs;
}
